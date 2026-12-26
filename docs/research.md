# AR-бег: ресерч и выбор стека

Декабрь 2026.

## Вывод

Основная версия: нативный iPhone, ARKit + RealityKit + MapKit. Первая рекомендация (веб) была ошибкой для этой идеи: ноты должны лежать на реальных дорожках, а Safari на iPhone не даёт AR с привязкой к миру. Веб остаётся запасным путём для Meta Ray-Ban Display.

- **Дорожки** берём из OpenStreetMap. Переходы через дорогу и лестницы исключены, ноты там не появляются.
- **Точность.** GPS ошибается на метры, компас на градусы. Бегун почти всегда на дорожке, поэтому GPS притягиваем к ней и по следу ARKit считаем поворот и сдвиг. В тестах на синтетических данных при ошибке GPS 3-5 м нота рисуется в 0,9-1,8 м от места (медиана), без этого было бы 4-7 м. На улице не измерено.
- **Люди на дорожке.** Ноты висят на 2,35 м, выше голов. Собирать можно с 6 м, обгонять и уклоняться не нужно. Прохожие закрывают ноты за собой (ARKit People Occlusion). Деревья и столбы закрывают их только на iPhone с LiDAR, на iPhone 16 его нет.

## Очки

| Очки | Что умеют для нас | Как туда попасть |
|---|---|---|
| Meta Ray-Ban Display | Экран 600×600, чёрный пиксель прозрачен. Датчики движения, геолокация через телефон | Веб-приложение по HTTPS или нативный Device Access Toolkit |
| Ray-Ban Meta, Oakley Meta HSTN, Vanguard | Экрана нет. Камера, микрофон, звук, датчики движения | Только Device Access Toolkit (iOS 17.2+, Android 10+) |

- Угол обзора Ray-Ban Display около 20°, цена $799, продажи только в США на середину 2026: по данным GlassKit, Meta на прочитанных страницах этого не указывает.
- Без очков можно разрабатывать в расширении Chrome [Meta Ray-Ban Display Simulator](https://chromewebstore.google.com/detail/jpjlmmodokemlepklkdbimceggpbjcll).
- Для запуска на очках нужен Developer Mode, а с 9 декабря 2026 ещё и подтверждённый аккаунт разработчика. Проверку лучше начать заранее.
- **Риск:** в документации веб-приложений Meta описан только синтез речи. Web Audio и WebGL не упомянуты. Это первое, что надо проверить на живых очках. Запасной план: музыку играет телефон, очки только рисуют.

## Что отбросили

| Вариант | Проблема |
|---|---|
| WebXR | Safari на iPhone не поддерживает |
| ARKit Geo Tracking | Работает только в выбранных городах |
| Expo | Рендер всё равно пришлось бы писать отдельно. HealthKit требует свой dev client, в Expo Go не работает |

## Health

- iOS: нативная оболочка пишет тренировку в HealthKit и читает пульс. Из браузера HealthKit недоступен.
- Android: Health Connect. Google Fit API закрывается в конце 2026, на него не опираться.

## Кто уже делает похожее

- [Stijn Spanhove](https://runtimewire.com/article/stijn-spanhove-ghost-race-meta-ray-ban-display), май 2026: веб-игра для Ray-Ban Display, гонка с собственным призраком из Strava, монеты за темп, зоны спринта. Самый близкий аналог.
- [RunAR Games](https://apps.apple.com/us/app/-/id6748455010): AR-ориентирование по GPS на телефоне.

Монеты сами по себе уже не новость. Отличие «Трека» в том, что награда звучит сразу и собирается из самой пробежки.

## Longevity-аргументы

- Геймификация повышает физическую активность: g = 0,42 (95% ДИ 0,14–0,69), 16 РКИ, 2407 участников ([JMIR 2022](https://www.jmir.org/2022/1/e26779)).
- Музыка немного снижает ощущаемую нагрузку (g = 0,22) и потребление кислорода (g = 0,15), 139 исследований ([Terry et al.](https://bura.brunel.ac.uk/bitstream/2438/19875/1/FullText-AAM.pdf)). Это про музыку вообще, не только про темп в шаг.
- **Слабое место:** Pokémon GO дал +955 шагов в день в первую неделю, а к шестой неделе эффект исчез ([BMJ 2016](https://www.eurekalert.org/news-releases/897507)). Жюри об этом спросит. Наш ответ, пока не проверенный: каждый забег создаёт новый трек.

Цифры взяты из выдержек поиска, полные тексты статей открыть не удалось. Перед питчем сверить.

## Источники по Meta

- [Веб-приложения](https://wearables.developer.meta.com/docs/develop/webapps), [экран](https://wearables.developer.meta.com/docs/develop/webapps/build/display-and-layout), [датчики](https://wearables.developer.meta.com/docs/develop/webapps/build/sensors-and-location), [тестирование](https://wearables.developer.meta.com/docs/develop/webapps/test/)
- [Device Access Toolkit](https://wearables.developer.meta.com/docs/develop/dat/), [FAQ](https://developers.meta.com/wearables/faq/), [обзор GlassKit](https://glasskit.app/docs/meta-ray-ban-display-sdk-explained)
- [WebXR на iOS](https://developer.apple.com/forums/thread/767133), [Google Fit](https://developer.android.com/health-and-fitness/health-connect/migration/fit)
