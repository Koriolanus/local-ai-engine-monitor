# PolyStrata Overlay — универсальный монитор локальных движков (v2.1.0)

Компактный полупрозрачный монитор **поверх всех окон Windows**, который сам находит запущенные локальные ИИ-движки и показывает выбранный. Историческое имя сохранено: проект вырос из монитора [PolyStrata](https://github.com/simplexai-labs/PolyStrata), и его подробный вид никуда не делся — он просто стал одним из адаптеров.

Один PowerShell-скрипт и WPF: без браузера, установщика, Electron и сторонних runtime-зависимостей. `docs/preview.png` — настоящий рендер окна из скрытого UI-теста, а не монтаж.

![Монитор движков: Ollama, загруженная модель и переключатель 1/3](docs/preview.png)

## Что видно теперь

| Движок / семейство | Как определяется | Что показывает | Чего честно не знает |
|---|---|---|---|
| **PolyStrata** | настроенный `baseUrl`; публичный `/metrics` или `/v1/status`; сигнатуры процессов `strata-poly`, `server.py` | весь прежний вид: модель, tok/s и prefill, prompt/cache, эксперты, резерв, драфты, очередь, GPU/CPU/RAM, история | — |
| **Ollama** | `/api/version` + `/api/ps`; при наличии дочернего runner — его `/slots` | версия, загруженные модели, `size_vram`, контекст, срок выгрузки, метаданные; с runner — **живые decode tok/s, PREFILL tok/s, обработанные/закэшированные токены промпта, сгенерировано, слоты, среднее и история** | `/api/ps` сам по себе не содержит tok/s или флага генерации; без дочернего runner показываются только факты daemon API. Оценки по `/slots` подписаны как оценки |
| **llama.cpp / llama-server** | `/props` + `/slots`; процессы `llama-server`, `llama-cli`, `llama-run` | модель, контекст, занятые/total слоты, промпт/обработано/кэш, `n_decoded`; **живой decode tok/s** по приросту `n_decoded`, **PREFILL tok/s** по приросту `n_prompt_tokens_processed`, среднее, последний замер и история | без `/slots` прогресса нет; скорость не показывается, пока нет двух измерений или пока счётчик не растёт; во время чтения промпта decode остаётся `—`, а не нулём; VRAM/GPU API не отдаёт |
| **LM Studio** | актуальный `GET /api/v1/models` (`models[].loaded_instances[]`), запасной старый `/api/v0/models` (`data[].state`). Если найден официальный `lms` CLI — дополнительно `lms ps --json` и пассивный `lms log stream --source model --filter output --stats --json` (подписчик переподключается после сбоя/перезапуска LM Studio) | всегда: загруженные модели, контекст, архитектура, квантизация, каталог. С официальным CLI: **живая фаза (`processingPrompt`/`generating`/`idle`) и очередь**, а после завершения ответа — **`tokens_per_second`, TTFT, входные/выходные/всего токенов, время ответа**, среднее и история завершённых ответов | официальный native REST не отдаёт tok/s, очередь или VRAM. Официальный CLI тоже не даёт живой поток tok/s: во время генерации показывается фаза/очередь и **прошлый завершённый замер**, явно подписанный «прошлый ответ»; после завершения он становится «последним ответом». Все числовые поля кроме `stopReason` необязательны: каждый новый ответ начинается с чистого листа, отсутствующее показывает `—`, не наследует скорость/TTFT/токены/время прошлого ответа и не дублирует историю. TTFT — официальная метрика, а не выдуманный prefill tok/s |
| **vLLM** | `/v1/models` с `owned_by="vllm"` + `/version` + официальный Prometheus `/metrics` (`vllm:*`) | running/waiting, **живые aggregate decode tok/s** по свежему приросту `generation_tokens_total`, **PREFILL tok/s** по свежему приросту `prompt_tokens_total − prompt_tokens_cached_total`, KV-cache occupancy как % (`kv_cache_usage_perc`, доля 0…1), накопительные токены/кэш, среднее и история измеренных значений. TTFT: среднее по приросту histogram sum/count для **новых первых токенов, попавших в histogram между опросами**; на плоском счётчике или после сброса окно не показывается, вместо него — текущее накопительное среднее с явной подписью «за всё время» | скорости показываются в hero/right только при свежем положительном приросте; при idle или паузе счётчика там `—`, а не прошлый замер; среднее и история пополняются только реальными приростами, история скрыта при idle. Нужны два разных показания счётчика; счётчики агрегируются по label-сериям `model_name`/`engine`; KV-cache — не свободная VRAM всей карты и не загрузка GPU; при конфликте `owned_by` и namespace показывается инвентарь с диагностикой, метрики не подключаются |
| **SGLang** | `/v1/models` с `owned_by="sglang"` + `/server_info` (или namespace `/metrics`) + официальный `/v1/loads?include=all` | сумма по DP-rank: running/waiting, токены/KV-занятость (`used / max_total_num_tokens`), память модели (`memory.weight_gb`, `memory.kv_cache_gb` — категории движка в его единицах ГБ), максимум cache hit по DP-рангам, версия/ускоритель; **decode tok/s** — прирост `decode_moments[5]`, делённый на время с предыдущего **изменения** счётчика; **PREFILL tok/s** — свежий прирост `total_prefill_uncached_tokens` за соседний опрос; среднее и история только по свежим decode-приростам | `/v1/loads` публикует decode-счётчики периодически (в официальном исходнике по умолчанию каждые 15 decode-итераций), поэтому одинаковые показания на промежуточных опросах не являются нулём и не укорачивают интервал; первый уже изменившийся снимок после idle/старта берётся только как новая опорная точка, скорость появляется со следующего изменения. Если наш свежий дельта-замер ещё недоступен, но активный движок отдаёт ненулевой `gen_throughput`, показывается **официальный gauge движка** с отдельной подписью; он не попадает в среднее и историю, а при отсутствии накопительного счётчика история недоступна вовсе. Prefill и idle публикуются сразу, поэтому следующий prefill измеряется по соседнему опросу и не разбавляется временем предыдущего decode. При idle или плоском счётчике без gauge hero/right показывают `—`, прошлая наша оценка не выдаётся за текущую. `decode_moments` может быть `null` до первого decode. Обычный `/v1/loads` работает без Prometheus; `gen_throughput`/`cache_hit_rate` могут быть нулевыми без `--enable-metrics`. Память — отчётные категории движка, не свободная VRAM карты |
| **Другие OpenAI-совместимые** (KoboldCpp, Jan, GPT4All, llamafile и др. из списка сигнатур) | `/v1/models`; имя семейства из процесса, если оно известно | reachable-статус, порт, число и список моделей | у них нет единого стандарта runtime-метрик: это инвентаризация, скорость/очередь/VRAM не выдумываются |
| **ComfyUI** | `/system_stats` + `/queue`; процесс `ComfyUI/main.py` | версия, выполняемые и ожидающие задачи, устройство GPU, VRAM total/used, RAM, PyTorch/Python | токенов здесь нет; tok/s не выдумывается. Если `/queue` не ответил, статус не считается idle |
| **Процессный резерв** | только чтение списка процессов Windows по известным именам | имя семейства, exe, PID, порт (если есть), WSS процесса, подсказка модели из `--model`/`-m` | если API не распознан — так и написано; метрики не фабрикуются |

Внутренние временные `llama-server.exe` под `ollama.exe` не показываются как отдельные движки: их приватные endpoint'ы привязываются к Ollama для live-оценки. Если Ollama их не создал (старая версия/другой runner), остаётся честный режим «загружена, tok/s недоступен».

### Автопоиск

- Читаются только **loopback TCP listeners этого ПК** (`netstat -ano -p tcp`, без сканирования LAN/интернета) и ограниченный список процессов-кандидатов через CIM.
- Кандидаты: известные порты (11434, 8188/8189, 1234, 8080, 8000/8001, 30000, 5000/5001, 7860, 1337, 8081), процессы известных семейств и явно заданные `extraEndpoints`.
- Тип определяется по реальному ответу API, а не только по имени процесса. Незнакомый сервис на «чужом» порту не станет движком из-за совпадения номера.
- Опрос и автопоиск идут в **отдельном фоновом runspace**. Окно, перетаскивание и сворачивание не ждут медленный или зависший HTTP-сервер.
- Новый движок появляется в течение `discoveryIntervalMs` (по умолчанию 5 с); исчезнувший убирается. Для экзотики на нестандартном порту добавьте endpoint в `extraEndpoints`.
- Неполный или неожиданный JSON не превращается в факт: если у llama.cpp в активном слоте нет `n_decoded`, tok/s остаётся `—`; если `/queue` ComfyUI не содержит двух ожидаемых массивов, очередь «недоступна», а не `0`/`idle`; если `/api/ps` Ollama упал при живом `/api/version`, резидентность помечается «нет данных», а не «модель не загружена».

## Управление

| Действие | Как |
|---|---|
| Выбрать движок | Совпадает с автовыбором: **активный** (generating/processing/очередь) → недавно активный (окно 30 с) → загруженный в память → стабильный порядок |
| Переключить / закрепить | Стрелки `‹` `›` в строке под шапкой; ручной выбор остаётся закреплённым, пока движок существует |
| Вернуть автовыбор | Нажать цветной счётчик позиции `2/3` (он же показывает подсказку); после исчезновения закреплённого движка автовыбор возвращается сам |
| Свернуть в плашку | Кнопка `–` в шапке: детали и переключатель скрываются, ширина 312 вместо 384; правый край остаётся на месте |
| Развернуть | Кнопка `▢` на плашке |
| Закрыть | `✕` всегда; `Esc` — когда окно в фокусе (просто кликните по виджету; сам по себе он фокус не крадёт) |
| Перетащить | Тянуть за шапку |
| Прозрачность | Колесо мыши над виджетом, 35–100 % |
| Второй экземпляр | Не откроется: именованный мьютекс с атомарной проверкой владельца |

Если движков нет, окно так и говорит — «Движки · не найдено», а не показывает красное «PolyStrata нет связи» вместо всего остального. Настроенный, но недоступный PolyStrata остаётся отдельной красной плашкой, только когда других онлайн-движков нет; в счётчик работающих он не входит.

## Быстрый старт

Требования: Windows 10/11 и встроенный Windows PowerShell 5.1. Node.js нужен **только для тестов**, не для работы.

```powershell
git clone https://github.com/Koriolanus/polystrata-overlay.git
cd polystrata-overlay
```

1. Запустите `PolyStrata-Overlay.bat` или `strata-overlay-launch.vbs` — консоль не появится, окно встанет справа вверху. Старое имя файлов сохранено для совместимости ярлыков.
2. Нужны нестандартный порт/ручной endpoint или ключ PolyStrata — скопируйте `overlay.config.example.json` в `overlay.config.json` и поправьте (файл уже в `.gitignore`).
3. Ярлык на рабочем столе (по желанию): `powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-Shortcut.ps1` (`-StartMenu` или `-Destination <path.lnk>` тоже поддерживаются; администратор не нужен).

## Настройка

Приоритет: встроенные значения → `overlay.config.json` рядом со скриптом → переменные среды → параметры командной строки. Конфиг v1.0.0 читается без изменений: новые поля необязательны.

| Параметр | По умолчанию | Назначение |
|---|---|---|
| `baseUrl` | `http://127.0.0.1:8080` | Адрес сервера PolyStrata |
| `configPath` | `""` | JSON-конфиг сервера PolyStrata, откуда можно взять `api_key`, если ключа нет в env. Относительный путь — от папки виджета. Не коммитить: там ключ |
| `intervalMs` | `1000` | Период фонового опроса, мс; минимум 250 |
| `apiKeyEnv` | `POLYSTRATA_API_KEY` | Имя переменной среды с Bearer-ключом PolyStrata |
| `discovery` | `true` | Автопоиск локальных движков; `false` — только `baseUrl` и `extraEndpoints` |
| `discoveryIntervalMs` | `5000` | Период пересканирования, мс; минимум 1000 |
| `lmsPath` | `""` | Необязательный полный путь к официальному `lms.exe` для LM Studio. Если пусто — ищется в `PATH`, `%USERPROFILE%\.lmstudio\bin\lms.exe`, `%LOCALAPPDATA%\lm-studio\bin\lms.exe`; также читается `LMSTUDIO_LMS_PATH`. REST-режим LM Studio работает и без CLI |
| `extraEndpoints` | `[]` | Массив URL вручную добавленных API. Тип определяется по отпечатку; ключ PolyStrata сюда не отправляется |

```json
{
  "baseUrl": "http://127.0.0.1:8080",
  "configPath": "C:\\path\\to\\polystrata\\server.json",
  "intervalMs": 1000,
  "apiKeyEnv": "POLYSTRATA_API_KEY",
  "discovery": true,
  "discoveryIntervalMs": 5000,
  "lmsPath": "",
  "extraEndpoints": ["http://127.0.0.1:1234"]
}
```

Переменные: `POLYSTRATA_CONFIG` переопределяет `configPath`; `POLYSTRATA_API_KEY` (или имя из `apiKeyEnv`) — ключ; `OVERLAY_EXTRA_ENDPOINTS` — дополнительные URL через `;`.

### Командная строка и диагностика

```powershell
# обычный скрытый запуск с окном
powershell -NoProfile -ExecutionPolicy Bypass -STA -File .\strata-overlay.ps1

# текстовый снимок авто-выбранного движка без GUI
powershell -NoProfile -ExecutionPolicy Bypass -File .\strata-overlay.ps1 -Snapshot

# кто найден: kind, name, online, active, loaded, port, pid, model
powershell -NoProfile -ExecutionPolicy Bypass -File .\strata-overlay.ps1 -List

# конкретный движок / ручной endpoint / только явные endpoint'ы без автопоиска
powershell -NoProfile -ExecutionPolicy Bypass -File .\strata-overlay.ps1 -Snapshot -Engine ollama
powershell -NoProfile -ExecutionPolicy Bypass -File .\strata-overlay.ps1 -Snapshot -ExtraEndpoint http://127.0.0.1:1234
powershell -NoProfile -ExecutionPolicy Bypass -File .\strata-overlay.ps1 -NoDiscovery -BaseUrl http://127.0.0.1:8080
```

`-Engine` ищет подстроку в `kind`, `id` или имени. `-Snapshot` с `-Engine polystrata` и прежние ключи `Online`, `Speed`, `Pre`, `HistoryCount` совместимы с v1 для сценариев PolyStrata. `-Snapshot` делает один опрос, поэтому вычисляемый по дельте tok/s у llama.cpp/Ollama в нём появится только в живом окне после второго замера — это нормально и честно.

## Безопасность и приватность

- Автопоиск **только читает**: TCP-таблицу, сведения о процессах Windows и публичные GET-эндпоинты. Он не запускает, не останавливает, не перезапускает и не настраивает движки. В внешнюю сеть запросы не уходят; автопоиск не сканирует LAN. Явно добавленный `extraEndpoints` с удалённым URL — намеренное действие пользователя.
- Ключ PolyStrata берётся из env или `configPath`, не печатается и не пишется в `overlay.log`. Он отправляется **только на настроенный `baseUrl`** и не отправляется на автообнаруженные или дополнительные endpoint'ы.
- Перед использованием ключа монитор проверяет, что endpoint отвечает как PolyStrata: публичным `/v1/status` или `/metrics` либо одной пробой с ключом после HTTP 401/403 только на настроенный адрес. Если сервис на этом порту отвечает как обычный не-PolyStrata API, ключ ему не отправляется, а плашка остаётся красной. При пропаже связи доверие сбрасывается до следующей проверки.
- Промпты и сгенерированный текст не читаются и не логируются: из `/slots` берутся только числовые счётчики; содержимое ответов других API не сохраняется. В лог пишутся только ошибки обновления/загрузки XAML/фонового цикла.
- Необязательный официальный `lms log stream --stats --json` по контракту LM Studio выдаёт строки, содержащие и текст ответа. Монитор читает поток только в памяти, немедленно отбрасывает текст и сохраняет исключительно числовые поля `tokensPerSecond`, `timeToFirstTokenSec`, количества токенов и времени; наружу, в лог или в UI сгенерированный текст не попадает.
- `overlay.config.json`, `overlay.log`, локальные пути и ключи не входят в репозиторий. В `overlay.log` не попадают заголовки, URL с токенами или командные строки процессов.

## Чем это отличается от существующего

Проверка prior art 25.12.2026 (подробный разбор с закреплёнными коммитами и исходниками сохранён в рабочих артефактах проекта; чужой код не копировался):

| | **PolyStrata Overlay v2** | [DingoOz/llm-visuals](https://github.com/DingoOz/llm-visuals) | [aleksandrreva-eng/llama-monitor](https://github.com/aleksandrreva-eng/llama-monitor) |
|---|---|---|---|
| Зрелость / лицензия | молодой проект, MIT | активный, ~252★, MIT; main `661fdab` | молодой, 0★ на момент проверки, MIT; main `776ebe6`, релиз v0.1.0 |
| Форма | прозрачный always-on-top **WPF-виджет**, zero-install PowerShell 5.1 | терминальный Rust/ratatui | Tauri/WebView2-виджет Windows 11, MSI |
| Охват | PolyStrata, Ollama, llama.cpp, LM Studio native, generic OpenAI API, ComfyUI; процессный резерв | широкий LLM-набор: llama.cpp, Ollama (включая дочерний `/slots`), vLLM, SGLang, Strata и др.; **ComfyUI нет** | пять ручных профилей: llama.cpp, vLLM, Ollama, Strata, generic OpenAI; LAN-скан вручную; ComfyUI нет |
| Автоподхват | loopback-слушатели + процессы + API-отпечатки; активность, автовыбор, ручной пин | процесс/argv-скан, затем HTTP-отпечатки; ручной rescan | автопоиск только в настройках, опрашивается один выбранный профиль |
| Наше преимущество | Windows zero-install, один компактный оконный виджет и для LLM-серверов, и для ComfyUI; сворачивание в плашку; ручное переключение | — | — |
| Чего у нас нет | графических панелей/алертов/экспорта и GPU через NVML; базовые runtime-метрики vLLM и SGLang теперь есть | — | — |

Мы берём идеи, а не код: у `llm-visuals` подсмотрели полезный принцип «сначала процесс/argv, затем HTTP-отпечатки» и использование дочернего `/slots` Ollama; у `llama-monitor` — сам факт, что такие виджеты уже бывают. Свой вклад — интеграция LLM и ComfyUI в одном zero-install WPF-окне, фоновая телеметрия без заморозки UI, безопасная проверка ключа, честные `—`/пояснения там, где API движка ничего не сообщает. Подробное сравнение v1 остаётся в истории git.

## Проверка

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
```

Набор под Windows PowerShell 5.1 (Node.js нужен только тестам, все серверы — локальные моки на 127.0.0.1):

- `tests/unit.ps1` — 298 проверок: разбор TCP-таблицы, классификация процессов, выбор/пин/окончание недавней активности, форматирование всех адаптеров, Prometheus-парсер (labels, e-нотация, timestamp, NaN, отсутствующие метрики), vLLM decode/prefill/TTFT-дельты, baseline через idle→active и fallback, сокрытие устаревших скоростей и PREFILL при idle/паузе, свежее окно TTFT и честное накопительное среднее после плоского счётчика/сброса, периодические SGLang-снимки `0,0,0,15,15,15,30` → 5 tok/s в среднем и истории без ложных нулей, первый изменившийся снимок после idle не становится завышенной скоростью, следующий prefill не разбавляется временем decode, SGLang load-snapshot и `gen_throughput` без ложной истории, честные заглушки, неизвестная резидентность Ollama и неполная очередь ComfyUI, фазы/TTFT/токены/история официального LM Studio CLI, минимальные события без наследования старых полей, отсутствие текста ответа в состоянии, мьютекс, отказы HTTP.
- `tests/universal.ps1` — 189 проверок: реальные HTTP-пути адаптеров на моках, PolyStrata с Bearer-ключом, Ollama без runner/с runner/с упавшим `/api/ps`, ComfyUI busy/idle/incomplete queue, llama.cpp два замера decode и отдельный prefill, vLLM официальные `/metrics` + дельты/TTFT/идентичность и конфликт `owned_by`, SGLang `/v1/loads` + дельты/`gen_throughput`, LM Studio v1/v0 и пассивные stats, generic OpenAI, битый JSON, висящий endpoint, неизвестные формы ответов, изоляция ключа, фоновый runspace.
- `tests/smoke.ps1` — исходный регрессионный smoke PolyStrata v1 (7 ключевых полей).
- `tests/ui-smoke.ps1` — скрытый off-screen WPF-прогон без ввода с рабочего стола: рендер, сворачивание 384→312, восстановление без дрейфа правого края, `‹`/`›` и пин, возврат автовыбора кликом по позиции, закрытие `✕` и `Esc`.

Тесты не заменяют живую проверку на каждой версии каждого движка: адаптеры написаны по публичным схемам и fixture-мокам; неизвестные формы ответов игнорируются, а не приводят к ложному «generated/loaded».

Живая проверка LM Studio 25.12.2026: официальный `llmster 0.1.6-1` (CLI commit `8099d2a`, бандл llama.cpp 2.89.0), модель `qwen/qwen3-0.6b`, изолированный `HOME`. Официальный `lms ps --json` во время запроса показал `generating → idle`; официальный пассивный `lms log stream --stats --json` отдал для завершённого ответа `tokensPerSecond ≈ 261.7`, `timeToFirstTokenSec ≈ 0.052`, 32 входных / 380 выходных / 412 всего токенов; тот же ответ API содержал `tokens_per_second ≈ 265.7`, TTFT ≈ 0.123 с. Фоновый poller виджета получил эти числа через официальный CLI и отрисовал `последний ответ · 380 ток.`, `TTFT`, `tok/s` без доступа к скрытому токену дочернего runner.

Там же проверено восстановление: принудительно завершённый `lms.exe log stream` был автоматически перезапущен через ~1.2 с (`reconnects=1`), после чего новый ответ снова дал `tokensPerSecond ≈ 262.8`, TTFT ≈ 0.015 с, 380 токенов. Без `lmsPath`/CLI остаётся REST-вид с моделями и контекстом.

Живая проверка vLLM 26.12.2026: официальный образ `vllm/vllm-openai-cpu:v0.36.0-x86_64` (Docker Desktop, Linux x86_64), модель `Qwen/Qwen3-0.6B`, `--max-model-len 1024 --max-num-seqs 2 --kv-cache-memory-bytes 2147483648 --enforce-eager --shm-size=2g`, порт `127.0.0.1:18000`. Реальный фоновый poller виджета увидел `idle → generating`: очередь `1`, KV-cache `0.7%`, **decode tok/s** менялся по живым замерам (например 6.6 → 3.1 tok/s), **PREFILL ≈ 96.1 tok/s** на свежем приросте промпта, история и среднее заполнялись; официальный запрос завершился `200`, 29 входных / 48 выходных токенов. На этом же прогоне независимый аудит обнаружил, что удержанные прошлые значения нельзя показывать как текущие, а периодические SGLang-снимки нельзя делить на короткий интервал пустых опросов. В финальной сборке это исправлено: hero и PREFILL показывают число только в опросе со свежим приростом, а при idle/паузе — `—`; интервал decode-дельты SGLang считается от предыдущего изменения счётчика; TTFT-окно существует только на свежем приросте histogram, иначе выводится текущее накопительное среднее с явной подписью. Эти правила подтверждены машинными регрессиями, включая периодические снимки SGLang; повторный тяжёлый контейнерный прогон после исправления отображения и алгоритма дельт не запускался. Контейнер, образ, том модели и временные файлы после проверки удалены.

SGLang проверен по официальным исходникам закреплённого релиза v1.0.1 и fixture-мокам его точной схемы `/v1/loads?include=all` (объект с `loads[]`, шесть `decode_moments`, `total_prefill_uncached_tokens`, память/очереди). Живой SGLang-контейнер в этом сеансе не запускался: официальный образ ориентирован на CUDA/Linux или Xeon-AMX CPU, а после официального vLLM-прогона мы не стали ставить второй тяжёлый образ. Это ограничение доказательств: SGLang-ветка проверена машинными тестами и сверкой с исходниками, но не живым запуском.

## Ограничения

- Только Windows; интерфейс русский. На Linux/macOS смотрите `llm-visuals`.
- Универсальность практическая, не магическая: известные семейства и API-формы + ручной `extraEndpoints`. Экзотический движок с незнакомым именем процесса на случайном порту сам не определится, пока вы не укажете его URL и он не ответит одним из поддержанных API.
- Нет универсального tok/s или свободной VRAM: каждый адаптер показывает только то, что реально отдаёт движок. Ollama без дочернего runner и LM Studio без официального CLI не дают скорости; даже с CLI LM Studio отдаёт tok/s только завершённого ответа. ComfyUI оперирует очередью и памятью устройства.
- vLLM и SGLang покрыты базовой runtime-телеметрией, но не графическими дашбордами/алертами и не NVML-метриками всей видеокарты. Экзотические OpenAI-совместимые серверы без стандартных счётчиков остаются инвентарём. LM Studio native с обязательным Bearer-токеном не поддерживается (открытый локальный REST — да).
- Значения процессов в резервном режиме обновляются при пересканировании, а не каждую секунду.
- Проверено на Windows PowerShell 5.1.28000/WPF и Windows 10/11-совместимом коде; Node.js в рантайме не нужен. Проект не официальный продукт PolyStrata; название и ссылка на оригинальный репозиторий указывают совместимость.

## Лицензия

[MIT](LICENSE). Используйте, меняйте и распространяйте; сохраняйте файл лицензии.

---

### English summary

**PolyStrata Overlay v2.1** is a compact, translucent, always-on-top Windows desktop widget that auto-discovers local AI engines. One self-contained Windows PowerShell 5.1/WPF script; no browser, installer or third-party runtime. It keeps the full PolyStrata metrics view and adds Ollama (residency; live decode and prefill estimates when its private llama-server child exposes `/slots`), llama.cpp (`/props` + `/slots`, independent two-poll decode and prefill deltas), **vLLM** (official `/metrics`: running/waiting, aggregate decode/prefill token deltas, KV-cache occupancy, token counters, TTFT histogram deltas), **SGLang** (official `/v1/loads?include=all`: aggregated running/waiting, decode/prefill cumulative deltas, KV occupancy, reported memory breakdown and engine `gen_throughput` fallback), ComfyUI (`/system_stats` + `/queue`), LM Studio native v1 with v0 fallback and optional official `lms` CLI enrichment (live phase/queue; passive completed-request tok/s, TTFT and token counts, clearly labelled as last/previous answer, never fabricated as live), generic OpenAI-compatible `/v1/models` inventory, and a read-only process-only fallback. Runtime flavor is accepted only when model ownership and telemetry identity agree. A background runspace performs all blocking I/O; the optional official LM Studio log subscriber keeps only numeric stats in memory and never renders or logs generated text. Auto-selection chooses active, then recently active, then loaded, then stable order; arrows pin a manual choice and the position chip returns to auto. `–` collapses to a thin status strip, `▢` restores, `✕`/`Esc` close, wheel changes opacity. Discovery is loopback-only; no engine control; the PolyStrata key is sent only to the configured URL and only after a Poly-compatible response/challenge. MIT licensed. Tests: `powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1` (Node.js only for local fixture servers).
