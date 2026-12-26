#!/bin/zsh
# Yangi versiya chiqaradi: ./release.sh 1.0.1
# Yig'adi -> zip + DMG -> appcast.xml (EdDSA imzo, kalit Keychain'da) -> commit, tag, push
# -> GitHub Release (zip + DMG) -> Cloudflare'ga sayt deploy.
# Foydalanuvchilardagi NowBar appcast'ni ko'rib, yangilanishni GitHub Release'dan yuklaydi.
set -e
cd "$(dirname "$0")"

VERSION="$1"
[[ "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "Foydalanish: ./release.sh 1.2.3"; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "Avval o'zgarishlarni commit qiling."; exit 1; }
grep -qx "## $VERSION" CHANGELOG.md || { echo "Avval CHANGELOG.md ga '## $VERSION' bo'limini yozing."; exit 1; }

REPO="khabibkhanov/nowbar"
SITE_URL="https://nowbar.renth.uz"
DIST="build/dist"

echo "$VERSION" > VERSION
NO_INSTALL=1 ./build.sh

rm -rf "$DIST" && mkdir -p "$DIST/updates"
# Sparkle yangilanishi uchun zip (foydalanuvchi ko'rmaydi). DMG alohida turadi: appcast faqat zip'dan.
ditto -c -k --keepParent build/NowBar.app "$DIST/updates/NowBar-$VERSION.zip"
# Saytdan yuklash uchun DMG: fonli oyna, NowBar va Applications yorlig'i orasida strelka - sudrab qo'yish kifoya.
# dmgbuild: pip3 install --user dmgbuild (Finder'ni boshqarmaydi, .DS_Store'ni o'zi yozadi).
python3 -m dmgbuild -s scripts/dmg-settings.py -D app=build/NowBar.app "NowBar" "$DIST/NowBar.dmg" >/dev/null 2>&1

# Reliz izohi CHANGELOG.md dagi "## $VERSION" bo'limidan olinadi.
NOTES=$(awk -v v="## $VERSION" '$0 == v {f=1; next} /^## / {f=0} f' CHANGELOG.md)
[ -n "$NOTES" ] || { echo "CHANGELOG.md da '## $VERSION' bo'limi yo'q."; exit 1; }
# Zip bilan bir xil nomli .txt appcast ichiga tushadi: ilova uni o'rnatishdan oldin ko'rsatadi.
echo "$NOTES" > "$DIST/updates/NowBar-$VERSION.txt"

rm -f site/appcast.xml # faqat oxirgi versiya yozilsin
vendor/sparkle/bin/generate_appcast --account nowbar --embed-release-notes \
    --download-url-prefix "https://github.com/$REPO/releases/download/v$VERSION/" \
    -o site/appcast.xml "$DIST/updates"

sed -i '' -E -e "s|<span id=\"version\">[^<]*</span>|<span id=\"version\">$VERSION</span>|" \
    -e "s|\"softwareVersion\": \"[^\"]*\"|\"softwareVersion\": \"$VERSION\"|" site/index.html
# GitHub raqamlarining zaxirasi: sahifada stats.js ularni jonli yangilaydi, GitHub javob bermasa shular qoladi.
STARS=$(gh api "repos/$REPO" --jq .stargazers_count)
DOWNLOADS=$(gh api "repos/$REPO/releases?per_page=100" --jq '[.[].assets[] | select(.name | endswith(".dmg")) | .download_count] | add // 0')
sed -i '' -E -e "s|<b id=\"stars\">[^<]*</b>|<b id=\"stars\">$STARS</b>|" \
    -e "s|<b id=\"downloads\">[^<]*</b>|<b id=\"downloads\">$DOWNLOADS</b>|" site/index.html
sed -i '' -E "s|<lastmod>[^<]*</lastmod>|<lastmod>$(date +%Y-%m-%d)</lastmod>|" site/sitemap.xml
python3 scripts/build-i18n.py >/dev/null # ruscha va inglizcha sahifalar (versiya bilan birga)

git add -A
git -c user.name="Khabibkhanov" -c user.email="hamidulloxon2002@gmail.com" commit -q -m "Release v$VERSION"
git tag "v$VERSION"
git push -q origin main --tags

# Avval fayllar, keyin sayt: appcast yangi zip'ga ishora qilganda zip allaqachon turgan bo'lishi kerak.
gh release create "v$VERSION" -R "$REPO" --title "NowBar $VERSION" --notes "$NOTES" \
    "$DIST/updates/NowBar-$VERSION.zip" "$DIST/NowBar.dmg"
./scripts/update-cask.sh "$VERSION" "$DIST/NowBar.dmg"
npx -y wrangler@4 deploy

echo "v$VERSION chiqarildi: $SITE_URL"
