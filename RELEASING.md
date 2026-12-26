# Releasing (maintainer)

```sh
./release.sh 1.0.1
```

Yig'adi, zip va DMG qiladi, `site/appcast.xml` ni imzolaydi, push qiladi, GitHub Release yaratadi va saytni Cloudflare'ga deploy qiladi.
Foydalanuvchilardagi NowBar yangilanishni fonda o'zi o'rnatadi.

Yangilanishlar Keychain'dagi Sparkle EdDSA kaliti bilan imzolanadi (`nowbar` account).
Kalitni yo'qotmang: zaxira uchun `vendor/sparkle/bin/generate_keys --account nowbar -x nowbar-private.key`
va faylni xavfsiz joyda saqlang (repo'ga qo'shmang). Kalitsiz eski foydalanuvchilarga yangilanish yuborib bo'lmaydi.

Statistika: `./scripts/stats.sh` - versiyalar bo'yicha yuklab olishlar (DMG = yangi o'rnatish, zip = yangilanish)
va [nowbar-feedback](https://github.com/khabibkhanov/nowbar-feedback) dagi ochiq fikrlar. Ilovaning o'zi statistika yubormaydi.
