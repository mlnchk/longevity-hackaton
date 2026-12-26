<img src="assets/icon.svg" width="64" height="64" alt="">

# Трек

AR-игра для бегунов на iPhone. Ноты лежат на реальных дорожках вокруг тебя. Чем больше собрал, тем насыщеннее и бодрее трек: 11 ступеней и финал. Рассчитано на новичка: первый звук в первую минуту, «Полный газ» около 20-й, финал к 25-30-й.

## Поставить на iPhone

1. `brew install xcodegen`, если его нет. Затем `cd ios && xcodegen && open Trek.xcodeproj`.
2. Xcode, Settings, Accounts: войти со своим Apple ID.
3. Проект Trek, цель Trek, Signing & Capabilities: в поле Team выбрать свой **Personal Team**. Если Xcode пишет, что Bundle Identifier занят, дописать к нему пару букв.
4. Подключить iPhone кабелем, на телефоне нажать «Доверять».
5. На телефоне: Настройки, Конфиденциальность и безопасность, Режим разработчика, включить. Телефон перезагрузится.
6. В Xcode сверху выбрать свой iPhone и нажать Run (⌘R).
7. Если телефон не открывает приложение: Настройки, Основные, VPN и управление устройством, доверять своему Apple ID.
8. Разрешить геопозицию, камеру и движение. Звук включить, лучше в наушниках.

С Personal Team приложение работает 7 дней, потом нужно снова нажать Run. Команду `xcodegen` можно запускать сколько угодно.

### Team и Bundle ID

Выбор из шага 3 переживает `xcodegen`: перед генерацией `ios/Config/keep-signing.sh` переносит Team и Bundle ID из проекта в `ios/Config/Local.xcconfig`. Этот файл не попадает в git. Его можно написать и руками:

```
DEVELOPMENT_TEAM = ABCDE12345
PRODUCT_BUNDLE_IDENTIFIER = app.trek.prototype.cmu26.dan
```

Без файла проект собирается для симулятора, а для iPhone Xcode попросит выбрать Team. Bundle ID по умолчанию задан в `ios/Config/Signing.xcconfig`.

## Как устроено

- `ios/Core`: логика без интерфейса. `PathNetwork` читает дорожки OpenStreetMap, `Aligner` совмещает мир ARKit с картой, `Run` раскладывает и собирает ноты, `Synth` синтезирует музыку. Тесты: `cd ios/Core && swift test`.
- `ios/App`: камера и 3D (`WorldView`), парк для симуляции (`Scenery`), карта и экраны (`Screens`), датчики и ход пробежки (`RunModel`).
- `ios/App/Resources/cmu.json`: вшитый участок, озёра Ang Kaew и Tad Chompoo на кампусе Chiang Mai University, центр 18.8054, 98.9487. © участники OpenStreetMap, ODbL.
- `app/`: первый веб-прототип, больше не развивается. Запуск: `npm start`.

Ресерч: [docs/research.md](docs/research.md).
