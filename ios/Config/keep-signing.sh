#!/bin/sh
# Запускается перед каждым xcodegen. Если Team или Bundle ID выбраны в самом Xcode, переносит их
# в Local.xcconfig, чтобы новый Trek.xcodeproj их подхватил.
cd "$(dirname "$0")" || exit 0
project=../Trek.xcodeproj/project.pbxproj
[ -f "$project" ] || exit 0
value() { sed -n "s/^[[:space:]]*$1 = \"\{0,1\}\([A-Za-z0-9.-]\{1,\}\)\"\{0,1\};.*/\1/p" "$project" | tail -n 1; }
team=$(value DEVELOPMENT_TEAM)
bundle=$(value PRODUCT_BUNDLE_IDENTIFIER)
[ "$bundle" = app.trek.prototype.cmu26 ] && bundle=
put() {
  [ -n "$2" ] || return 0
  touch Local.xcconfig
  { grep -v "^$1 *=" Local.xcconfig; echo "$1 = $2"; } > Local.xcconfig.new
  mv Local.xcconfig.new Local.xcconfig
  echo "Config/Local.xcconfig: $1 = $2"
}
put DEVELOPMENT_TEAM "$team"
put PRODUCT_BUNDLE_IDENTIFIER "$bundle"
