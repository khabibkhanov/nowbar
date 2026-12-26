import AudioToolbox
import Combine
import CoreAudio
import Foundation
import os

/// Tizimning ovoz chiqish qurilmasi: ovoz balandligi, ovozsiz rejim va qurilmani almashtirish (ochiq CoreAudio).
/// Taymer yo'q: o'zgarishlar CoreAudio tinglovchilari orqali keladi (klaviaturadagi ovoz tugmalari ham).
final class AudioOutput: ObservableObject {
    struct Device: Identifiable, Equatable {
        let id: AudioDeviceID
        let name: String
        /// Qurilma qayta ulanganda ham o'zgarmaydi (`id` o'zgaradi).
        let uid: String
        let isBluetooth: Bool
        var isUSB = false
    }

    static let shared = AudioOutput()

    @Published private(set) var devices: [Device] = []
    @Published private(set) var current = AudioDeviceID(kAudioObjectUnknown)
    @Published private(set) var volume: Float = 0
    @Published private(set) var muted = false
    /// HDMI va ba'zi tashqi qurilmalarda ovozni Mac boshqara olmaydi: unda slayder yashiriladi.
    @Published private(set) var canSetVolume = false
    @Published private(set) var canMute = false
    /// Ovoz NowBar'dan tashqarida o'zgardi (klaviatura tugmalari, menyu satri): island buni bir zum ko'rsatadi.
    let changedOutside = PassthroughSubject<Void, Never>()

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let devicesAddress = address(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal)
    private static let defaultAddress = address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
    // VirtualMainVolume umumiy (main) elementi yo'q qurilmalarda ham ishlaydi: kanallarni o'zi boshqaradi.
    private static let volumeAddress = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                               kAudioDevicePropertyScopeOutput)
    private static let muteAddress = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)

    private let queue = DispatchQueue.main
    private lazy var devicesListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.reloadDevices() }
    private lazy var defaultListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.reloadCurrent() }
    /// Ovoz/mute o'zgarishlari alohida navbatda o'qiladi (Bluetooth qurilmada o'qish ham sekin bo'lishi mumkin),
    /// natija main'da e'lon qilinadi: klaviatura tugmasi bosilganda island qotmaydi.
    private let reader = DispatchQueue(label: "uz.khabibkhanov.nowbar.volume-read", qos: .userInitiated)
    private let readDevice = OSAllocatedUnfairLock(initialState: AudioDeviceID(kAudioObjectUnknown))
    private lazy var levelListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.readLevelInBackground() }
    /// Tinglovchi qo'yilgan qurilma (almashganda eskisidan olib tashlanadi).
    private var observed = AudioDeviceID(kAudioObjectUnknown)
    /// Bluetooth qurilmada ovozni yozish sekin: slayder surilganda main thread qotmasligi uchun yozuv alohida
    /// navbatda, oraliq qiymatlar tashlab yuboriladi (faqat oxirgisi yoziladi).
    private let writer = DispatchQueue(label: "uz.khabibkhanov.nowbar.volume", qos: .userInteractive)
    private let pendingVolume = OSAllocatedUnfairLock<(device: AudioDeviceID, level: Float)?>(initialState: nil)
    /// O'zimiz yozgan qiymatlarning qaytgan aks-sadosi slayderni orqaga tortmasin.
    private var lastWrite = Date.distantPast
    private static let echoWindow: TimeInterval = 0.4
    /// Aks-sado oynasida e'tiborsiz qolgan tashqi o'zgarish yo'qolmasin: oyna tugagach bir marta qayta o'qiladi.
    private var echoRecheck: DispatchWorkItem?

    private init() {
        var devicesAddress = Self.devicesAddress, defaultAddress = Self.defaultAddress
        AudioObjectAddPropertyListenerBlock(Self.system, &devicesAddress, queue, devicesListener)
        AudioObjectAddPropertyListenerBlock(Self.system, &defaultAddress, queue, defaultListener)
        reloadDevices()
        reloadCurrent()
    }

    /// Ovoz darajasiga mos belgi (ovozsiz rejimda chizilgan karnay).
    var symbol: String {
        switch muted ? 0 : volume {
        case 0: return "speaker.slash.fill"
        case ..<0.34: return "speaker.wave.1.fill"
        case ..<0.67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }

    // MARK: Commands

    func setVolume(_ value: Float) {
        guard canSetVolume else { return }
        let level = min(max(value, 0), 1)
        volume = level
        lastWrite = Date()
        echoRecheck?.cancel()
        let recheck = DispatchWorkItem { [weak self] in self?.recheckAfterWrites() }
        echoRecheck = recheck
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.echoWindow + 0.05, execute: recheck)
        let idle = pendingVolume.withLock { pending in
            defer { pending = (current, level) }
            return pending == nil
        }
        if idle {
            writer.async { [pendingVolume] in
                while let next = pendingVolume.withLock({ pending in defer { pending = nil }; return pending }) {
                    var level = next.level
                    var address = Self.volumeAddress
                    AudioObjectSetPropertyData(next.device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &level)
                }
            }
        }
        // Slayder surilsa ovoz ham qaytsin (tizimdagi kabi).
        if muted, level > 0 { setMuted(false) }
    }

    func setMuted(_ value: Bool) {
        guard canMute else { return }
        var flag: UInt32 = value ? 1 : 0
        var address = Self.muteAddress
        AudioObjectSetPropertyData(current, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &flag)
        muted = value
    }

    func select(_ device: AudioDeviceID) {
        var id = device
        var address = Self.defaultAddress
        AudioObjectSetPropertyData(Self.system, &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &id)
    }

    // MARK: State

    private func reloadDevices() {
        devices = Self.read(Self.system, Self.devicesAddress, [AudioDeviceID]())
            .filter { Self.hasOutput($0) && !Self.isHidden($0) }
            .map { Device(id: $0, name: Self.string($0, kAudioObjectPropertyName) ?? "?",
                          uid: Self.string($0, kAudioDevicePropertyDeviceUID) ?? "", isBluetooth: Self.isBluetooth($0),
                          isUSB: Self.transport($0) == kAudioDeviceTransportTypeUSB) }
    }

    private func reloadCurrent() {
        let device: AudioDeviceID = Self.read(Self.system, Self.defaultAddress, AudioDeviceID(kAudioObjectUnknown))
        if device != observed {
            var volumeAddress = Self.volumeAddress, muteAddress = Self.muteAddress
            if observed != kAudioObjectUnknown {
                AudioObjectRemovePropertyListenerBlock(observed, &volumeAddress, reader, levelListener)
                AudioObjectRemovePropertyListenerBlock(observed, &muteAddress, reader, levelListener)
            }
            readDevice.withLock { $0 = device }
            AudioObjectAddPropertyListenerBlock(device, &volumeAddress, reader, levelListener)
            AudioObjectAddPropertyListenerBlock(device, &muteAddress, reader, levelListener)
            observed = device
        }
        current = device
        canSetVolume = Self.isSettable(device, Self.volumeAddress)
        canMute = Self.isSettable(device, Self.muteAddress)
        reloadLevel()
    }

    private func reloadLevel() {
        apply(level: Self.read(current, Self.volumeAddress, Float32(0)),
              mute: Self.read(current, Self.muteAddress, UInt32(0)) != 0, notify: false)
    }

    /// Yozuvlar tugagach (writer navbati ketma-ket) haqiqiy darajani o'qiydi: main bloklanmaydi,
    /// sekin (Bluetooth) qurilmada eski qiymat slayderni orqaga sakratmaydi.
    private func recheckAfterWrites() {
        let device = current, stamp = lastWrite
        writer.async { [weak self] in
            let level = Self.read(device, Self.volumeAddress, Float32(0))
            let mute = Self.read(device, Self.muteAddress, UInt32(0)) != 0
            DispatchQueue.main.async {
                guard let self, device == self.current, stamp == self.lastWrite else { return }
                if level != self.volume { self.volume = level }
                if mute != self.muted { self.muted = mute }
            }
        }
    }

    /// `reader` navbatida: tinglovchi chaqirganda.
    private func readLevelInBackground() {
        let device = readDevice.withLock { $0 }
        let level = Self.read(device, Self.volumeAddress, Float32(0))
        let mute = Self.read(device, Self.muteAddress, UInt32(0)) != 0
        DispatchQueue.main.async { [weak self] in
            guard let self, device == self.current else { return }
            self.apply(level: level, mute: mute, notify: true)
        }
    }

    private func apply(level: Float, mute: Bool, notify: Bool) {
        let outside = Date().timeIntervalSince(lastWrite) > Self.echoWindow
        let changed = (outside && level != volume) || mute != muted
        if outside, level != volume { volume = level }
        if mute != muted { muted = mute }
        if notify, changed, outside { changedOutside.send() }
    }

    /// Ovozni joriy darajaga nisbatan o'zgartiradi (scroll).
    func adjustVolume(by delta: Float) {
        setVolume((muted ? 0 : volume) + delta)
    }

    // MARK: CoreAudio

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func read<T: BitwiseCopyable>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ fallback: T) -> T {
        var address = address
        var value = fallback
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(object, &address),
              AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return fallback }
        return value
    }

    private static func read(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress,
                             _ fallback: [AudioDeviceID]) -> [AudioDeviceID] {
        var address = address
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr else { return fallback }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return fallback }
        return ids
    }

    private static func isSettable(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(object, &address),
              AudioObjectIsPropertySettable(object, &address, &settable) == noErr else { return false }
        return settable.boolValue
    }

    private static func hasOutput(_ device: AudioDeviceID) -> Bool {
        var address = address(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func isHidden(_ device: AudioDeviceID) -> Bool {
        read(device, address(kAudioDevicePropertyIsHidden, kAudioObjectPropertyScopeGlobal), UInt32(0)) != 0
    }

    private static func transport(_ device: AudioDeviceID) -> UInt32 {
        read(device, address(kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal), UInt32(0))
    }

    private static func isBluetooth(_ device: AudioDeviceID) -> Bool {
        let type = transport(device)
        return type == kAudioDeviceTransportTypeBluetooth || type == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func string(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector, kAudioObjectPropertyScopeGlobal)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
