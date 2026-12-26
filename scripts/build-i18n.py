#!/usr/bin/env python3
"""site/index.html (o'zbekcha, asl nusxa) dan site/ru/index.html va site/en/index.html ni yasaydi.

Tarjima jadvali shu yerda. Asl sahifada biror matn o'zgarsa, skript xato beradi (qaysi qator topilmaganini aytadi):
shunda jadvalni yangilang. release.sh har relizda ishga tushiradi, shuning uchun versiya ham sinxron qoladi.
"""
import os
import sys

ROOT = os.path.join(os.path.dirname(__file__), '..', 'site')
SOURCE = os.path.join(ROOT, 'index.html')

# (o'zbekcha, ruscha, inglizcha). Har bir o'zbekcha matn sahifada aynan bir marta uchrashi kerak.
STRINGS = [
    ('<html lang="uz">', '<html lang="ru">', '<html lang="en">'),
    ("<title>NowBar - Mac uchun Dynamic Island: Spotify, Yandex Music, YouTube notch'da</title>",
     '<title>NowBar - Dynamic Island для Mac: Spotify, Яндекс Музыка, YouTube в вырезе экрана</title>',
     '<title>NowBar - Free Dynamic Island for Mac: now playing in the notch (Spotify, YouTube, Apple Music)</title>'),
    ('''<meta name="description" content="Mac notch'i atrofida hozir qo'yilgan musiqani ko'rsatadigan Dynamic Island. Spotify, Yandex Music, YouTube va boshqalar.">''',
     '<meta name="description" content="Бесплатный Dynamic Island для MacBook: показывает, что сейчас играет, вокруг выреза экрана. Spotify, Яндекс Музыка, YouTube и другие. Открытый код.">',
     '<meta name="description" content="Free, open-source Dynamic Island for the MacBook notch. Shows what\'s playing in Spotify, Apple Music, YouTube, Yandex Music and more, with album colors and playback controls.">'),
    ('<link rel="canonical" href="https://nowbar.renth.uz/">',
     '<link rel="canonical" href="https://nowbar.renth.uz/ru/">',
     '<link rel="canonical" href="https://nowbar.renth.uz/en/">'),
    ('<meta property="og:locale" content="uz_UZ">', '<meta property="og:locale" content="ru_RU">', '<meta property="og:locale" content="en_US">'),
    ('<meta property="og:url" content="https://nowbar.renth.uz/">',
     '<meta property="og:url" content="https://nowbar.renth.uz/ru/">',
     '<meta property="og:url" content="https://nowbar.renth.uz/en/">'),
    ('<meta property="og:title" content="NowBar - Mac uchun Dynamic Island">',
     '<meta property="og:title" content="NowBar - Dynamic Island для Mac">',
     '<meta property="og:title" content="NowBar - Dynamic Island for Mac">'),
    ('''<meta property="og:description" content="Hozir qo'yilgan musiqa doim ko'z oldingizda - notch atrofida.">''',
     '<meta property="og:description" content="Музыка, которая сейчас играет, всегда перед глазами - вокруг выреза экрана.">',
     '<meta property="og:description" content="What\'s playing, always in sight - right around the notch.">'),
    ('''<meta property="og:image:alt" content="NowBar: Mac notch'i atrofidagi Dynamic Island, hozir qo'yilgan qo'shiq bilan">''',
     '<meta property="og:image:alt" content="NowBar: Dynamic Island вокруг выреза MacBook с играющей песней">',
     '<meta property="og:image:alt" content="NowBar: a Dynamic Island around the MacBook notch showing the current song">'),
    ('<meta name="twitter:title" content="NowBar - Mac uchun Dynamic Island">',
     '<meta name="twitter:title" content="NowBar - Dynamic Island для Mac">',
     '<meta name="twitter:title" content="NowBar - Dynamic Island for Mac">'),
    ('''<meta name="twitter:description" content="Hozir qo'yilgan musiqa doim ko'z oldingizda - notch atrofida. Tekin, ochiq kod.">''',
     '<meta name="twitter:description" content="Музыка всегда перед глазами - вокруг выреза экрана. Бесплатно, открытый код.">',
     '<meta name="twitter:description" content="What\'s playing, always in sight - around the notch. Free and open source.">'),
    ('''"description": "Mac notch'i atrofida hozir qo'yilgan musiqani ko'rsatadigan Dynamic Island. Spotify, Apple Music, Yandex Music, YouTube va boshqalar bilan ishlaydi.",''',
     '"description": "Dynamic Island для выреза MacBook: показывает, что сейчас играет. Работает со Spotify, Apple Music, Яндекс Музыкой, YouTube и другими.",',
     '"description": "Dynamic Island for the MacBook notch that shows what\'s playing. Works with Spotify, Apple Music, Yandex Music, YouTube and more.",'),
    ('"url": "https://nowbar.renth.uz/",', '"url": "https://nowbar.renth.uz/ru/",', '"url": "https://nowbar.renth.uz/en/",'),
    ('"inLanguage": "uz",', '"inLanguage": "ru",', '"inLanguage": "en",'),
    ('<a class="brand" href="/">', '<a class="brand" href="/ru/">', '<a class="brand" href="/en/">'),
    ('''<nav><a href="#imkoniyatlar">Imkoniyatlar</a><a href="#ornatish">O'rnatish</a><a href="#maxfiylik">Maxfiylik</a><a class="gh" href="https://github.com/khabibkhanov/nowbar" aria-label="GitHub" title="GitHub"><svg viewBox="0 0 16 16" fill="currentColor" aria-hidden="true"><use href="#github-mark"/></svg></a></nav>''',
     '<nav><a href="#imkoniyatlar">Возможности</a><a href="#ornatish">Установка</a><a href="#maxfiylik">Приватность</a><a class="gh" href="https://github.com/khabibkhanov/nowbar" aria-label="GitHub" title="GitHub"><svg viewBox="0 0 16 16" fill="currentColor" aria-hidden="true"><use href="#github-mark"/></svg></a></nav>',
     '<nav><a href="#imkoniyatlar">Features</a><a href="#ornatish">Install</a><a href="#maxfiylik">Privacy</a><a class="gh" href="https://github.com/khabibkhanov/nowbar" aria-label="GitHub" title="GitHub"><svg viewBox="0 0 16 16" fill="currentColor" aria-hidden="true"><use href="#github-mark"/></svg></a></nav>'),
    ('<span class="langs"><b>UZ</b><a href="/ru/" hreflang="ru">RU</a><a href="/en/" hreflang="en">EN</a></span>',
     '<span class="langs"><a href="/" hreflang="uz">UZ</a><b>RU</b><a href="/en/" hreflang="en">EN</a></span>',
     '<span class="langs"><a href="/" hreflang="uz">UZ</a><a href="/ru/" hreflang="ru">RU</a><b>EN</b></span>'),
    ('<a class="btn small" href="/yuklab">Yuklab olish</a>', '<a class="btn small" href="/download/NowBar.dmg">Скачать</a>', '<a class="btn small" href="/download/NowBar.dmg">Download</a>'),
    ("aria-controls=\"nowbar\">Tepadagi NowBar ishlaydi, sinab ko'ring</button>",
     'aria-controls="nowbar">NowBar наверху работает, попробуйте</button>',
     'aria-controls="nowbar">The NowBar above works, try it</button>'),
    ("<p class=\"try-note\">Demo qo'shiqlari o'ylab topilgan va shu sahifaning o'zida chalinadi.</p>",
     '<p class="try-note">Песни в демо вымышленные и играют прямо на этой странице.</p>',
     '<p class="try-note">The demo songs are made up and play right on this page.</p>'),
    ('''<h1>Musiqangiz <span class="accent">notch'da</span>.</h1>''',
     '<h1>Музыка <span class="accent">в вырезе</span> экрана.</h1>',
     '<h1>Your music, <span class="accent">in the notch</span>.</h1>'),
    ("<p class=\"lead\">NowBar - Mac uchun Dynamic Island. Hozir nima qo'yilgani doim ko'z oldingizda, boshqaruv esa bir harakatda.</p>",
     '<p class="lead">NowBar - бесплатный Dynamic Island для Mac. То, что сейчас играет, всегда перед глазами, а управление - в одно движение.</p>',
     '<p class="lead">NowBar is a free Dynamic Island for your Mac. What\'s playing stays in sight, and the controls are one move away.</p>'),
    ('''<span class="meta">Tekin · Versiya <span id="version">''', '<span class="meta">Бесплатно · Версия <span id="version">', '<span class="meta">Free · Version <span id="version">'),
    ('</span> · macOS 14+ · Apple Silicon va Intel</span>', '</span> · macOS 14+ · Apple Silicon и Intel</span>', '</span> · macOS 14+ · Apple Silicon and Intel</span>'),
    ('title="Ochiq kod GitHub\'da">', 'title="Открытый код на GitHub">', 'title="Open source on GitHub">'),
    ('<span class="sr-only">Ochiq kod GitHub\'da.</span>', '<span class="sr-only">Открытый код на GitHub.</span>', '<span class="sr-only">Open source on GitHub.</span>'),
    ('title="GitHub yulduzlari">', 'title="Звёзды на GitHub">', 'title="GitHub stars">'),
    ('<span class="sr-only">GitHub yulduzlari:</span>', '<span class="sr-only">Звёзды на GitHub:</span>', '<span class="sr-only">GitHub stars:</span>'),
    ('title="Yuklab olishlar">', 'title="Загрузки">', 'title="Downloads">'),
    ('<span class="sr-only">Yuklab olishlar:</span>', '<span class="sr-only">Загрузки:</span>', '<span class="sr-only">Downloads:</span>'),
    ('<p class="eyebrow">Imkoniyatlar</p>', '<p class="eyebrow">Возможности</p>', '<p class="eyebrow">Features</p>'),
    ("<h2>Kichkina, lekin hamma narsasi joyida</h2>", '<h2>Маленький, но всё на месте</h2>', '<h2>Small, with everything in place</h2>'),
    ('<h3>Istalgan pleyer</h3>', '<h3>Любой плеер</h3>', '<h3>Any player</h3>'),
    ("<p>Spotify, Yandex Music, YouTube, Apple Music - macOS'da nima o'ynasa, o'sha ko'rinadi.</p>",
     '<p>Spotify, Яндекс Музыка, YouTube, Apple Music - что бы ни играло в macOS, это будет видно.</p>',
     '<p>Spotify, Apple Music, YouTube, Yandex Music - whatever macOS is playing shows up.</p>'),
    ('<h3>Muqova rangida</h3>', '<h3>В цвет обложки</h3>', '<h3>Album colors</h3>'),
    ("<p>Har qo'shiqda rang muqovaga qarab o'zgaradi. Yoki pleyer rangida: Spotify yashil, YouTube qizil.</p>",
     '<p>Цвет меняется под обложку каждой песни. Или в цвет плеера: Spotify зелёный, YouTube красный.</p>',
     "<p>The accent follows each song's artwork. Or the player's own color: Spotify green, YouTube red.</p>"),
    ('<h3>Yengil</h3>', '<h3>Лёгкий</h3>', '<h3>Lightweight</h3>'),
    ("<p>Fonda deyarli 0% CPU. Musiqa yo'q paytda ko'rinmaydi, kompyuter yonganda o'zi ishga tushadi.</p>",
     '<p>Почти 0% CPU в фоне. Без музыки не виден, запускается вместе с Mac.</p>',
     '<p>Near 0% CPU in the background. Hidden when nothing plays, starts with your Mac.</p>'),
    ('<h3>Bir harakatda boshqaruv</h3>', '<h3>Управление в одно движение</h3>', '<h3>One-move controls</h3>'),
    ("<p>Pauza, keyingi, oldingi va progress bar'ni bosib kerakli joyga o'tish.</p>",
     '<p>Пауза, следующий, предыдущий и перемотка нажатием на полосу.</p>',
     '<p>Pause, next, previous, and tap the progress bar to seek.</p>'),
    ("<h3>O'zi yangilanadi</h3>", '<h3>Обновляется сам</h3>', '<h3>Updates itself</h3>'),
    ("<p>Yangi versiya fonda o'zi yuklanadi va musiqa chalinmayotgan paytda o'rnatiladi. Hech narsa bosish shart emas.</p>",
     '<p>Новая версия скачивается в фоне и ставится, когда ничего не играет. Нажимать ничего не нужно.</p>',
     '<p>New versions download in the background and install while nothing is playing. Nothing to click.</p>'),
    ("<h3>Notch'ga moslashadi</h3>", '<h3>Под ваш вырез</h3>', '<h3>Fits your notch</h3>'),
    ("<p>Har bir MacBook'ning notch o'lchami avtomatik aniqlanadi. Notch'siz Mac'da menu bar o'rtasida chiqadi.</p>",
     '<p>Размер выреза каждого MacBook определяется автоматически. На Mac без выреза - по центру строки меню.</p>',
     '<p>The notch size of every MacBook is detected automatically. On Macs without a notch it sits in the middle of the menu bar.</p>'),
    ('<span>va boshqalar</span>', '<span>и другие</span>', '<span>and more</span>'),
    ("<p class=\"eyebrow\">O'rnatish</p>", '<p class="eyebrow">Установка</p>', '<p class="eyebrow">Install</p>'),
    ('<h2>Bir daqiqada tayyor</h2>', '<h2>Готово за минуту</h2>', '<h2>Ready in a minute</h2>'),
    ("<p class=\"sub\">NowBar App Store'dan emas, shuning uchun birinchi ochishda macOS bir marta ruxsat so'raydi. Terminal kerak emas.</p>",
     '<p class="sub">NowBar не из App Store, поэтому при первом запуске macOS один раз спросит разрешение. Терминал не нужен.</p>',
     "<p class=\"sub\">NowBar isn't from the App Store, so macOS asks for permission once on first launch. No Terminal needed.</p>"),
    ('<h3>Yuklab oling</h3><p>DMG\'ni oching va <b>NowBar</b>\'ni <b>Applications</b> papkasiga sudrab tashlang.</p>',
     '<h3>Скачайте</h3><p>Откройте DMG и перетащите <b>NowBar</b> в папку <b>Applications</b>.</p>',
     '<h3>Download</h3><p>Open the DMG and drag <b>NowBar</b> into <b>Applications</b>.</p>'),
    ("<h3>Oching va ruxsat bering</h3><p>macOS ogohlantirsa: <b>System Settings → Privacy &amp; Security</b> → pastda <b>Open Anyway</b>.</p>",
     '<h3>Откройте и разрешите</h3><p>Если macOS предупредит: <b>Системные настройки → Конфиденциальность и безопасность</b> → внизу <b>Всё равно открыть</b>.</p>',
     '<h3>Open and allow</h3><p>If macOS warns you: <b>System Settings → Privacy &amp; Security</b> → <b>Open Anyway</b> at the bottom.</p>'),
    ("<h3>Musiqa qo'ying</h3><p>Island notch atrofida paydo bo'ladi. Sichqonchani olib borsangiz ochiladi.</p>",
     '<h3>Включите музыку</h3><p>Остров появится вокруг выреза. Наведите курсор - он раскроется.</p>',
     '<h3>Play some music</h3><p>The island appears around the notch. Hover over it to expand.</p>'),
    ('''    <p class="sub" style="margin-top:22px"><a href="/yuklab">Rasmli batafsil yo'riqnoma →</a></p>\n''', '', ''),
    ('<p class="sub brew">Homebrew bilan: ', '<p class="sub brew" style="margin-top:22px">Через Homebrew: ', '<p class="sub brew" style="margin-top:22px">With Homebrew: '),
    ('<p class="eyebrow">Maxfiylik</p>', '<p class="eyebrow">Приватность</p>', '<p class="eyebrow">Privacy</p>'),
    ("<h2>Qo'shiqlaringiz sizda qoladi</h2>", '<h2>Ваша музыка остаётся у вас</h2>', '<h2>Your music stays with you</h2>'),
    ('''<p><b>NowBar o'zicha hech qanday ma'lumot yubormaydi.</b> Nima eshitayotganingiz sizning Mac'ingizda qoladi. Ilova internetga faqat yangi versiya bormi deb tekshirish uchun chiqadi. Qo'shiq matni sukut bo'yicha o'chiq: uni o'zingiz yoqsangiz, matn ochiq turganda qo'shiq nomi, ijrochisi va davomiyligi lrclib.net'ga yuboriladi. Faqat siz o'zingiz "Fikr bildirish" orqali yozgan xabar yuboriladi, xohlasangiz qo'shimcha texnik ma'lumot bilan (versiya, macOS, Mac modeli). Nima yuborilishini forma oldindan ko'rsatadi. NowBar kodi ochiq: buni <a href="https://github.com/khabibkhanov/nowbar">GitHub'da</a> o'zingiz tekshirishingiz mumkin.</p>''',
     '<p><b>NowBar сам ничего не отправляет.</b> То, что вы слушаете, остаётся на вашем Mac. В интернет приложение выходит только чтобы проверить обновления. Текст песен по умолчанию выключен: если вы его включите, то, пока текст открыт, название, артист и длительность песни отправляются на lrclib.net. Кроме этого отправляется лишь то, что вы сами напишете через «Отзыв», и по желанию техническая информация (версия, macOS, модель Mac) - форма заранее показывает, что именно. Код NowBar открыт: проверьте сами на <a href="https://github.com/khabibkhanov/nowbar">GitHub</a>.</p>',
     '<p><b>NowBar sends nothing on its own.</b> What you listen to stays on your Mac. The app only goes online to check for updates. Lyrics are off by default: if you turn them on, the title, artist and length of the song are sent to lrclib.net while the lyrics are open. The only other thing ever sent is feedback you write yourself, optionally with technical details (version, macOS, Mac model) that the form shows you first. NowBar is open source: check it yourself on <a href="https://github.com/khabibkhanov/nowbar">GitHub</a>.</p>'),
    ("<h2>Sinab ko'ring</h2>", '<h2>Попробуйте</h2>', '<h2>Give it a try</h2>'),
    ("<p class=\"sub\">Yoqmasa - Applications'dan o'chirib tashlang, iz qolmaydi.</p>",
     '<p class="sub">Не понравится - удалите из Applications, следов не останется.</p>',
     "<p class=\"sub\">Don't like it? Delete it from Applications, nothing is left behind.</p>"),
    ("<span>NowBar · tekin va ochiq kod</span>", '<span>NowBar · бесплатно и с открытым кодом</span>', '<span>NowBar · free and open source</span>'),
    ('<a href="https://github.com/khabibkhanov/nowbar/blob/main/LICENSE">MIT litsenziya</a> · Ichida:',
     '<a href="https://github.com/khabibkhanov/nowbar/blob/main/LICENSE">Лицензия MIT</a> · Внутри:',
     '<a href="https://github.com/khabibkhanov/nowbar/blob/main/LICENSE">MIT License</a> · Built with:'),
]
# Bir necha marta uchraydigan matnlar: hammasi almashtiriladi.
REPEATED = [
    ('Mac uchun yuklab olish', 'Скачать для Mac', 'Download for Mac'),
    ('href="/yuklab"', 'href="/download/NowBar.dmg"', 'href="/download/NowBar.dmg"'),
]


def build(index):
    html = open(SOURCE, encoding='utf-8').read()
    for row in STRINGS:
        count = html.count(row[0])
        if count != 1:
            sys.exit(f"build-i18n: asl sahifada {count} marta topildi (1 bo'lishi kerak):\n  {row[0][:100]}")
        html = html.replace(row[0], row[index])
    for row in REPEATED:
        if row[0] not in html:
            sys.exit(f"build-i18n: asl sahifada topilmadi:\n  {row[0]}")
        html = html.replace(row[0], row[index])
    return html


for index, lang in ((1, 'ru'), (2, 'en')):
    os.makedirs(os.path.join(ROOT, lang), exist_ok=True)
    with open(os.path.join(ROOT, lang, 'index.html'), 'w', encoding='utf-8') as f:
        f.write(build(index))
    print(f"site/{lang}/index.html")
