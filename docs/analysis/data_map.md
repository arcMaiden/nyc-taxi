# Карта данных: NYC Yellow Taxi, январь 2024

Роль: аналитик. Документ описывает предметную область, сущности, физическую модель, карту данных и классификацию данных. На его основе сделан `sql/schema.sql`, а дальше делаются матрица доступа и аналитические запросы.

Источники: файл поездок `yellow_tripdata_2024-01.parquet` (2 964 624 строки, 19 полей), справочник зон `taxi_zone_lookup.csv` (265 зон) и [словарь TLC](https://www.nyc.gov/assets/tlc/downloads/pdf/data_dictionary_trip_records_yellow.pdf) (коды вендоров, тарифов и способов оплаты).

## 1. Описание предметной области

База данных хранит учёт поездок жёлтого такси Нью-Йорка: время и зоны посадки и высадки, расстояние, число пассажиров, способ оплаты и стоимость каждой поездки. Зоны сгруппированы по округам и типам обслуживания, а каждую поездку фиксирует оборудование одного из поставщиков (вендоров). В рамках проекта автоматизируются процессы:

- загрузка месячных файлов поездок во временную таблицу `staging_trips`;
- проверка качества строк (даты, расстояние, суммы, коды справочников) и перенос прошедших проверку строк в основные таблицы;
- расчёт отчётов и витрины: выручка по зонам, часам суток и способам оплаты;
- поиск подозрительных поездок (слишком дешёвые, нулевое расстояние, нарушенный порядок времени);
- разграничение доступа к финансовым данным по ролям.

Базой будут пользоваться аналитики такси-оператора или регулятора, диспетчеры и руководители парка, а также администратор БД. На основе данных решают, в какие зоны направлять машины, в какие часы растут спрос и чаевые, как распределены способы оплаты по округам и где возможны ошибки таксометров. Данные содержат время и места поездок, но не содержат имён и идентификаторов людей.

## 2. Сущности и связи

| № | Сущность | Назначение | Ключевые атрибуты | PK | FK |
|---|----------|------------|-------------------|----|----|
| 1 | `boroughs` | Округа города | `borough_name` | `borough_id` | нет |
| 2 | `service_zones` | Типы обслуживания зон | `service_zone_name` | `service_zone_id` | нет |
| 3 | `taxi_zones` | Справочник зон такси, по которым фиксируются посадка и высадка | `zone_name`, `borough_id`, `service_zone_id` | `location_id` | `borough_id` → `boroughs`; `service_zone_id` → `service_zones` |
| 4 | `vendors` | Поставщики оборудования, фиксирующего поездки | `vendor_name` | `vendor_id` | нет |
| 5 | `rate_codes` | Тарифные коды | `description` | `rate_code_id` | нет |
| 6 | `payment_types` | Способы оплаты | `description` | `payment_type_id` | нет |
| 7 | `trips` | Факт поездки: время, маршрут между зонами, расстояние, пассажиры, оплата | `pickup_datetime`, `dropoff_datetime`, `trip_distance`, `pickup_location_id`, `dropoff_location_id` | `trip_id` | `vendor_id` → `vendors`; `rate_code_id` → `rate_codes`; `payment_type_id` → `payment_types`; `pickup_location_id` и `dropoff_location_id` → `taxi_zones` |
| 8 | `trip_charges` | Стоимость поездки: тариф, сборы, чаевые, сумма начислений | `fare_amount`, `tip_amount`, `total_amount` | `trip_id` | `trip_id` → `trips` |

Связи между сущностями:

- Один округ и один тип обслуживания включают много зон (`boroughs` → `taxi_zones` и `service_zones` → `taxi_zones`, 1:N).
- Одна зона может быть местом посадки и высадки многих поездок (`taxi_zones` → `trips`, 1:N). В `trips` два внешних ключа на `taxi_zones`: `pickup_location_id` (посадка) и `dropoff_location_id` (высадка), оба обязательные.
- Один вендор и один способ оплаты связаны со многими поездками (1:N). Тарифный код тоже (1:N), но у поездки он может быть не указан.
- Одной поездке соответствует одна запись о стоимости (`trips` → `trip_charges`, 1:1). Стоимость вынесена в отдельную таблицу, чтобы права на финансовые данные можно было выдавать отдельно от данных о поездке.

## 3. Физическая модель данных

### Ключи

У каждой таблицы есть первичный ключ. Для `boroughs`, `service_zones` и `trips` это суррогатный ключ с автонумерацией: у округов и типов обслуживания в источнике нет кодов, а у поездки нет естественного ключа (время посадки не уникально). У `taxi_zones`, `vendors`, `rate_codes` и `payment_types` ключ это код из источника. Ключ `trip_charges.trip_id` одновременно ссылается на `trips` (связь 1:1, при удалении поездки стоимость удаляется вместе с ней).

| Внешний ключ | Ссылается на | Обязателен |
|--------------|--------------|------------|
| `taxi_zones.borough_id` | `boroughs.borough_id` | Да |
| `taxi_zones.service_zone_id` | `service_zones.service_zone_id` | Да |
| `trips.vendor_id` | `vendors.vendor_id` | Да |
| `trips.rate_code_id` | `rate_codes.rate_code_id` | Нет |
| `trips.payment_type_id` | `payment_types.payment_type_id` | Да |
| `trips.pickup_location_id` | `taxi_zones.location_id` | Да |
| `trips.dropoff_location_id` | `taxi_zones.location_id` | Да |
| `trip_charges.trip_id` | `trips.trip_id` | Да |

### Ограничения

- `NOT NULL` у всех атрибутов, кроме `passenger_count`, `rate_code_id`, `store_and_fwd_flag`, `congestion_surcharge` и `airport_fee`: в источнике эти поля пусты в части строк, и такие строки мы не отбрасываем.
- `UNIQUE` у названий в справочниках. У `zone_name` его нет: в справочнике TLC есть повторяющиеся названия зон.
- `CHECK` защищают от заведомо неверных данных: `dropoff_datetime > pickup_datetime`, длительность поездки не больше 24 часов, `trip_distance > 0`, `fare_amount > 0`, `total_amount > 0`, `passenger_count >= 0`, `store_and_fwd_flag` только `Y` или `N`, коды справочников положительные.

### Типы данных

| Тип | Где | Почему |
|-----|-----|--------|
| `NUMERIC(8,2)`, `NUMERIC(9,2)` | суммы, расстояние | Точные десятичные числа без ошибок округления, как у `float`; важно для сумм выручки |
| `SMALLINT` | коды, ссылки на справочники, `passenger_count` | Значения не больше 265, занимает 2 байта вместо 4: в таблице миллионы строк |
| `BIGINT` | `trips.trip_id`, `trip_charges.trip_id` | Таблица растёт примерно на 3 млн строк в месяц, `BIGINT` исключает переполнение |
| `TIMESTAMP` | `pickup_datetime`, `dropoff_datetime` | В источнике время без часового пояса |
| `CHAR(1)` | `store_and_fwd_flag` | Два значения: `Y` и `N` |
| `VARCHAR(n)` | названия | Названия короткие, длина ограничена |

### Индексы

Для первичных ключей и `UNIQUE` PostgreSQL создаёт индексы сам. Дополнительно создаются три индекса B-tree:

| Индекс | Поля | Зачем |
|--------|------|-------|
| `idx_trips_pickup_datetime` | `pickup_datetime` | Отчёты за период и по часам суток |
| `idx_trips_pickup_zone_time` | `pickup_location_id`, `pickup_datetime` | Выручка и число поездок по зоне посадки за период; первая колонка обслуживает и соединение с `taxi_zones` |
| `idx_trips_dropoff_location` | `dropoff_location_id` | Соединения и группировки по зоне высадки: внешний ключ PostgreSQL не индексирует сам |

Не индексируем `vendor_id`, `rate_code_id` и `payment_type_id`: в них не больше 7 значений, и по такому индексу планировщик всё равно читает почти всю таблицу. `taxi_zones` слишком мала (265 строк). `BRIN` по `pickup_datetime` был бы компактнее, но он работает только если строки лежат в таблице примерно по времени посадки, а для загрузки из файла это не гарантировано, поэтому выбран B-tree.

### Загрузка данных

Исходные строки загружаются в `staging_trips` как есть (19 полей, без ограничений). Эта технологическая таблица создаётся на этапе загрузки и в число 8 сущностей не входит. В `trips` и `trip_charges` попадают только строки, прошедшие проверку:

1. `pickup_datetime` внутри загружаемого месяца.
2. `dropoff_datetime` позже `pickup_datetime`, длительность не больше 24 часов.
3. `trip_distance > 0`.
4. `fare_amount > 0`.
5. `total_amount > 0`.
6. Коды вендора, тарифа и способа оплаты есть в справочниках, зоны посадки и высадки есть в `taxi_zones` (пустой код тарифа допустим).

Правила 2–6 дублируются ограничениями в `schema.sql`. Строки, не прошедшие проверку, остаются только в `staging_trips`. Пустые значения пяти полей из раздела «Ограничения» нарушением не считаются и загружаются как `NULL`.

Для отчётов, запросов и витрин берётся поле `total_amount`, которое называется «сумма начислений». По словарю TLC это общая сумма, начисленная пассажирам, без чаевых наличными. Сумма отдельных компонентов не используется: у части строк (в основном `VendorID = 1`) она расходится с `total_amount`.

## 4. Карта данных

Тип данных указан для PostgreSQL. «Ссылочный» показывает, на какое поле ссылается внешний ключ.

| Источник | Сущность | Атрибут | Тип данных | Пример значения | Обязательность | Уникальность | Ссылочный | Примечание |
|----------|----------|---------|------------|-----------------|----------------|--------------|-----------|------------|
| генерируется | `boroughs` | `borough_id` | SMALLINT, identity | 1 | Да | Да | Нет | открытые данные |
| csv `Borough` | `boroughs` | `borough_name` | VARCHAR(30) | Queens | Да | Да | Нет | открытые данные |
| генерируется | `service_zones` | `service_zone_id` | SMALLINT, identity | 1 | Да | Да | Нет | открытые данные |
| csv `service_zone` | `service_zones` | `service_zone_name` | VARCHAR(30) | Boro Zone | Да | Да | Нет | открытые данные |
| csv `LocationID` | `taxi_zones` | `location_id` | SMALLINT | 1 | Да | Да | Нет | открытые данные |
| csv `Zone` | `taxi_zones` | `zone_name` | VARCHAR(100) | Newark Airport | Да | Нет | Нет | открытые данные |
| csv `Borough` | `taxi_zones` | `borough_id` | SMALLINT | 1 | Да | Нет | → boroughs.borough_id | открытые данные |
| csv `service_zone` | `taxi_zones` | `service_zone_id` | SMALLINT | 1 | Да | Нет | → service_zones.service_zone_id | открытые данные |
| parquet `VendorID` | `vendors` | `vendor_id` | SMALLINT | 2 | Да | Да | Нет | открытые данные |
| словарь TLC | `vendors` | `vendor_name` | VARCHAR(60) | Curb Mobility, LLC | Да | Да | Нет | открытые данные |
| parquet `RatecodeID` | `rate_codes` | `rate_code_id` | SMALLINT | 1 | Да | Да | Нет | открытые данные |
| словарь TLC | `rate_codes` | `description` | VARCHAR(40) | Standard rate | Да | Да | Нет | открытые данные |
| parquet `payment_type` | `payment_types` | `payment_type_id` | SMALLINT | 1 | Да | Да | Нет | открытые данные |
| словарь TLC | `payment_types` | `description` | VARCHAR(40) | Credit card | Да | Да | Нет | открытые данные |
| генерируется | `trips` | `trip_id` | BIGINT, identity | 1 | Да | Да | Нет | открытые данные |
| parquet `VendorID` | `trips` | `vendor_id` | SMALLINT | 2 | Да | Нет | → vendors.vendor_id | открытые данные |
| parquet `tpep_pickup_datetime` | `trips` | `pickup_datetime` | TIMESTAMP | 2024-01-01 00:57:55 | Да | Нет | Нет | открытые данные |
| parquet `tpep_dropoff_datetime` | `trips` | `dropoff_datetime` | TIMESTAMP | 2024-01-01 01:17:43 | Да | Нет | Нет | открытые данные |
| parquet `passenger_count` | `trips` | `passenger_count` | SMALLINT | 1 | Нет | Нет | Нет | открытые данные |
| parquet `trip_distance` | `trips` | `trip_distance` | NUMERIC(9,2) | 1.72 | Да | Нет | Нет | открытые данные |
| parquet `RatecodeID` | `trips` | `rate_code_id` | SMALLINT | 1 | Нет | Нет | → rate_codes.rate_code_id | открытые данные |
| parquet `store_and_fwd_flag` | `trips` | `store_and_fwd_flag` | CHAR(1) | N | Нет | Нет | Нет | открытые данные |
| parquet `PULocationID` | `trips` | `pickup_location_id` | SMALLINT | 186 | Да | Нет | → taxi_zones.location_id | открытые данные |
| parquet `DOLocationID` | `trips` | `dropoff_location_id` | SMALLINT | 79 | Да | Нет | → taxi_zones.location_id | открытые данные |
| parquet `payment_type` | `trips` | `payment_type_id` | SMALLINT | 2 | Да | Нет | → payment_types.payment_type_id | открытые данные |
| генерируется | `trip_charges` | `trip_id` | BIGINT | 1 | Да | Да | → trips.trip_id | открытые данные |
| parquet `fare_amount` | `trip_charges` | `fare_amount` | NUMERIC(8,2) | 17.70 | Да | Нет | Нет | коммерческая тайна |
| parquet `extra` | `trip_charges` | `extra` | NUMERIC(8,2) | 1.00 | Да | Нет | Нет | коммерческая тайна |
| parquet `mta_tax` | `trip_charges` | `mta_tax` | NUMERIC(8,2) | 0.50 | Да | Нет | Нет | коммерческая тайна |
| parquet `tip_amount` | `trip_charges` | `tip_amount` | NUMERIC(8,2) | 0.00 | Да | Нет | Нет | коммерческая тайна |
| parquet `tolls_amount` | `trip_charges` | `tolls_amount` | NUMERIC(8,2) | 0.00 | Да | Нет | Нет | коммерческая тайна |
| parquet `improvement_surcharge` | `trip_charges` | `improvement_surcharge` | NUMERIC(8,2) | 1.00 | Да | Нет | Нет | коммерческая тайна |
| parquet `congestion_surcharge` | `trip_charges` | `congestion_surcharge` | NUMERIC(8,2) | 2.50 | Нет | Нет | Нет | коммерческая тайна |
| parquet `Airport_fee` | `trip_charges` | `airport_fee` | NUMERIC(8,2) | 0.00 | Нет | Нет | Нет | коммерческая тайна |
| parquet `total_amount` | `trip_charges` | total_amount (в отчётах «сумма начислений») | NUMERIC(8,2) | 22.70 | Да | Нет | Нет | коммерческая тайна |

## 5. Классификация данных

| Категория | Атрибуты | Обоснование |
|-----------|----------|-------------|
| Персональные данные (152-ФЗ) | в наборе отсутствуют | См. пояснение ниже |
| Коммерческая тайна | `trip_charges`: `fare_amount`, `extra`, `mta_tax`, `tip_amount`, `tolls_amount`, `improvement_surcharge`, `congestion_surcharge`, `airport_fee`, `total_amount` | Финансовые данные с ограниченным доступом: выручка и структура начислений |
| Открытые данные | все справочники, ключи и атрибуты `trips` (время, зоны, расстояние, число пассажиров, вендор, тариф, способ оплаты, флаг) | Данные о поездках без стоимости и справочные коды |

**Персональные данные.** По 152-ФЗ это информация, относящаяся к прямо или косвенно определяемому физическому лицу. В данных TLC нет имён, номеров водителей, телефонов, номеров карт и лицензий, а поездка описана только временем, зонами города и суммами, поэтому человека по ним определить нельзя. Время и зоны станут косвенными ПДн, только если связать поездки с данными о пассажире или водителе, но такие данные в нашу модель не добавляются.

**Коммерческая тайна.** Исходный набор TLC опубликован открыто, поэтому в реальности эти данные коммерческой тайной не были бы. В проекте мы моделируем систему оператора такси, для которого выручка и структура начислений имеют коммерческую ценность, поэтому относим их к коммерческой тайне и закрываем отдельными правами.

**Открытые данные.** Остальные данные TLC публикует открыто, и они не содержат ПДн, поэтому свободный доступ к ним допустим.


## Уточнение по реализации

При загрузке также проверяется, что сумма начислений не меньше основной стоимости. Порог оценки риска выбран для учебного примера. Исходные строки остаются в staging_trips.
