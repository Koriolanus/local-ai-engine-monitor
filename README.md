# PolyStrata Overlay

Компактный полупрозрачный монитор локального инференса **поверх всех окон Windows**. Один файл PowerShell + WPF, без браузера, установщика и сторонних зависимостей. Создан для [PolyStrata](https://github.com/simplexai-labs/PolyStrata) и показывает то, что важно при работе Qwen4-35B-A3B на 8‑ГБ видеокарте: скорость декодирования и prefill, попадания в кэш промпта, **занятость expert-cache в VRAM**, резерв VRAM, **принятие драфтов**, очередь, а также GPU/CPU/RAM и итоги запросов.

![PolyStrata Overlay: живой пример поверх рабочего стола](docs/preview.png)

> Это независимый наборный виджет сообщества, не официальный проект PolyStrata. Он не содержит кода движка или игры и работает только через публичный HTTP API сервера.

## Чем отличается от существующих мониторов

Идея «показывать метрики локального LLM» не новая, и мы **не первый always-on-top виджет для PolyStrata**. Вот честное сравнение с двумя близкими открытыми проектами (проверено 25 декабря 2026):

| | **PolyStrata Overlay** | [DingoOz/llm-visuals](https://github.com/DingoOz/llm-visuals) | [aleksandrreva-eng/llama-monitor](https://github.com/aleksandrreva-eng/llama-monitor) |
|---|---|---|---|
| Форма | Полупрозрачный always-on-top **виджет рабочего стола** (WPF) | Терминальный truecolor-дашборд (Rust/ratatui) | Always-on-top виджет Windows 11 (Tauri/Svelte) |
| Установка | **Ничего не ставить**: встроенный Windows PowerShell 5.1 + `.bat` | Rust-сборка или релизный бинарник | `.msi` из релиза v0.1.0; адаптер Strata есть в `main`, но не в этом релизе |
| Охват движков | Только **PolyStrata** (`/metrics`, `/v1/status`) | Широкий: llama.cpp, Ollama, vLLM, SGLang, Strata и др. | llama.cpp, vLLM, Ollama, OpenAI-совместимые профили; Strata/PolyStrata — в `main` |
| Поля PolyStrata | expert slots, expert-cache МиБ, свободно VRAM, **число `reserve_mib`**; **принято/предложено драфтов за всё время и за последний запрос**, очередь, история tok/s | Приём спекулятивного декодирования, throughput/контекст; terminal-панели и алерты | В `main`: context, prefill/decode, **`expert_slots`, `expert_cache_mib`, `vram_free_mib`, `draft_accept_pct` последнего запроса**, GPU/RAM-метрики. `reserve_mib`, очередь и пожизненные итоги драфтов в Strata-парсере не найдены |
| Windows | Основная платформа; PowerShell 5.1 + WPF | Поддержка в релизах; в README на 25.12.2026 сказано, что Windows-ветка ещё не запускалась автором | Windows 11 |
| Зависимости | Только встроенный WPF и Windows PowerShell | Rust toolchain (или бинарник), Windows Terminal | Tauri/WebView2-приложение |

**Ниша узкая, и её нельзя честно назвать свободной.** Пересечение с `llama-monitor` (`main`, коммит `776ebe6`) большое: это тоже floating always-on-top виджет Windows для Strata/PolyStrata, и он уже показывает expert slots, expert-cache, свободную VRAM и процент принятых драфтов последнего запроса. Его адаптер написан по ответам PolyStrata 0.1.39. Но на 25.12.2026 единственный опубликованный релиз `llama-monitor` — v0.1.0 от 12.09.2026 с одним MSI, и Strata-адаптера в нём нет; поддержка PolyStrata доступна только из `main` и требует сборки.

Наш вариант — другой компромисс, а не дубликат один-в-один: **один PowerShell-скрипт и WPF, ноль установки и сборки**, русский интерфейс, пожизненные итоги принятых/предложенных драфтов вместе с процентом последнего запроса, очередь, числовой резерв VRAM, история tok/s. Но у нас **нет** цветной полосы заполнения контекста, алертов, телеметрии NVML напрямую и автоопределения сервера, как у более крупных проектов. Если нужно больше возможностей и вы готовы собирать/ставить Tauri-приложение — берите `llama-monitor` или `llm-visuals`. Наша ниша: **минималистичный zero-install оверлей на PowerShell для русскоязычных тюнеров PolyStrata/Qwen**.

Слово «резерв» в виджете означает только число `engine.reserve_mib` из ответа сервера; прогноза «когда кончится резерв» здесь нет. Поиск GitHub по `polystrata overlay` / `polystrata monitor` не выдал `llama-monitor` (он называется иначе); на него указала ручная проверка исходников и списка движков. Поиск также нашёл соседние `strata-gfx906-overlay` (аппаратный слой AMD MI50), `PolyStrataHerd` (runtime) и `tiel-polystrata` (лаунчер), но они не являются тем же самым виджетом.

## Быстрый старт

Требования: Windows 10/11, встроенный Windows PowerShell 5.1, запущенный сервер PolyStrata с HTTP API (по умолчанию `http://127.0.0.1:8080`).

```powershell
git clone https://github.com/Koriolanus/polystrata-overlay.git
cd polystrata-overlay
```

1. Запустите `PolyStrata-Overlay.bat` (или `strata-overlay-launch.vbs`). Консоль не появится, виджет встанет в правом верхнем углу.
2. Если сервер на другом адресе или требует API-ключ — скопируйте `overlay.config.example.json` в `overlay.config.json` и поправьте параметры (см. ниже).
3. Чтобы сделать ярлык на рабочем столе, выполните один раз:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-Shortcut.ps1
```

Ярлык создаётся только для текущего пользователя: без администратора, без копирования файлов и без записи в реестр. `-StartMenu` положит его в «Программы», `-Destination <path.lnk>` — куда скажете.

## Настройка

Параметры можно задать в `overlay.config.json` рядом со скриптом (шаблон — `overlay.config.example.json`). Приоритет: встроенные значения → `overlay.config.json` → переменные среды → параметры командной строки. Для `configPath` переменная `POLYSTRATA_CONFIG` переопределяет значение из файла, а явный `-ConfigPath` переопределяет её.

| Параметр | По умолчанию | Назначение |
|---|---|---|
| `baseUrl` | `http://127.0.0.1:8080` | Адрес HTTP API PolyStrata. Виджет опрашивает `GET /metrics`, запасной — `GET /v1/status`. |
| `configPath` | `""` | Путь к JSON-конфигу, с которым запущен сервер PolyStrata; из него виджет может взять `api_key`, если ключа нет в переменной среды. Относительный путь считается от папки виджета. **Сам файл в репозиторий не кладите: в нём ключ.** |
| `intervalMs` | `1000` | Период опроса, миллисекунды; значения меньше 250 поднимаются до 250. |
| `apiKeyEnv` | `POLYSTRATA_API_KEY` | Имя переменной среды, в которой лежит Bearer-ключ. Значение по умолчанию менять не обязательно. |

Пример `overlay.config.json` для сервера с ключом:

```json
{
  "baseUrl": "http://127.0.0.1:8080",
  "configPath": "C:\\path\\to\\polystrata\\server.json",
  "intervalMs": 1000,
  "apiKeyEnv": "POLYSTRATA_API_KEY"
}
```

Ключ можно не указывать в конфиге виджета, а передать через переменную среды процесса:

```powershell
$env:POLYSTRATA_API_KEY = "<ваш ключ>"
.\PolyStrata-Overlay.bat
```

Или позволить виджету прочитать поле `api_key` из JSON-конфига PolyStrata по `configPath`. Ключ отправляется только на `baseUrl` в заголовке `Authorization: Bearer ...`, не печатается и не пишется в `overlay.log`.

Переменная `POLYSTRATA_CONFIG` переопределяет `configPath` из `overlay.config.json`; явный параметр `-ConfigPath` имеет приоритет над ней.

### Параметры командной строки

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\strata-overlay.ps1 `
  -BaseUrl http://127.0.0.1:8080 `
  -ConfigPath C:\path\to\strata-server.json `
  -IntervalMs 1000
```

`-Snapshot` печатает один текстовый снимок показаний и выходит без GUI — удобно для скриптов и проверки связи:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\strata-overlay.ps1 -Snapshot
```

## Управление

| Действие | Как |
|---|---|
| Перетащить | Тянуть за шапку (точка + «PolyStrata») |
| Прозрачность | Колесо мыши над виджетом, 35–100 % |
| Закрыть | Кнопка × или `Esc`, когда окно в фокусе |
| Второй экземпляр | Не откроется: именованный мьютекс на сессию |

## Что показывает

| Строка | Данные из API |
|---|---|
| Шапка | Имя модели, версия движка, фактический контекст; точка/статус: `generating · answering`, `idle`, `выгружена`, `нет связи` |
| Крупно слева | Скорость декодирования tok/s: живая при генерации, в покое — последний ответ; рядом среднее и прошлый ответ |
| Справа | `PREFILL tok/s` — средняя скорость чтения промпта |
| График | История tok/s за последние 60 отсчётов (`history.tok_s`) |
| промпт / генерация | Токены промпта, попадание в кэш (сколько и %), сгенерировано / максимум, время |
| эксперты | Сколько экспертов держится в VRAM, размер expert-cache (МиБ), свободно VRAM (МиБ), резерв (МиБ) |
| драфты | Принято/предложено за всё время (%), % последнего запроса, очередь |
| GPU | Загрузка %, температура °C, мощность Вт, занято/всего VRAM ГиБ |
| CPU / RAM / аптайм | Загрузка CPU %, RAM занято/всего ГиБ, время работы сервера |
| итого | Число запросов, всего выдано токенов, всего входных токенов |

### Как это устроено

- `strata-overlay.ps1` — обычный WPF-виджет под Windows PowerShell 5.1. Он раз в `intervalMs` делает HTTP GET к `GET /metrics` и `GET /v1/status`; первого обычно достаточно.
- Движок, PID и внутренние структуры процесса не читаются. Если в новой или старой версии сервера нет поля или эндпоинта, виджет не падает, а показывает `—`. Если `api_key` нужен, а его нет, сервер вернёт 401, и виджет покажет «нет связи»; при наличии ключа он повторяет запрос с ним.
- При перезапуске движка (например, смена режима fast/deep) виджет пережидает недоступность (красная точка, «нет связи») и сам возвращается к данным.
- Правки движка и сервера не требуются. Виджет работает с публичным HTTP API и не заменяет веб-монитор `/api-monitor`.

## Безопасность и приватность

- Единственные сетевые запросы — GET на `baseUrl/metrics` и `baseUrl/v1/status`. Никакой телеметрии, автообновлений и обращений к сторонним сайтам нет.
- По умолчанию `baseUrl` — loopback `127.0.0.1`; наружу ничего не уходит. Если указать удалённый `http://`-адрес, Bearer-ключ пойдёт по сети открытым текстом — используйте доверенную сеть, VPN или HTTPS-прокси.
- `overlay.config.json` и `overlay.log` добавлены в `.gitignore`. В `overlay.log` пишутся только ошибки обновления/загрузки XAML, без ключей и промптов.
- В репозитории нет ключей, путей конкретного пользователя и конфигов сервера; пример конфига обезличен.

## Проверка

В каталоге `tests/` есть дымовой тест без GUI: `tests/mock-server.mjs` поднимает локальный фейковый PolyStrata с обязательной авторизацией, а `tests/smoke.ps1` запускает `strata-overlay.ps1 -Snapshot` под Windows PowerShell 5.1 и сверяет показатели.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\smoke.ps1
```

Для самого теста нужен Node.js в `PATH`; для работы виджета — нет. Тест не заменяет визуальную проверку окна: он проверяет разбор API, форматирование и путь с ключом.

## Ограничения

- Только Windows: интерфейс построен на WPF/PowerShell 5.1. На Linux/macOS не работает; там смотрите `llm-visuals`.
- Интерфейс на русском языке.
- Один сервер и один профиль в одном окне; это не мультисерверный дашборд.
- Значения GPU/CPU/RAM — те, что отдаёт сервер в `/metrics`; виджет не опрашивает NVML/драйвер сам. Если сервер не прислал поле, будет `—`.
- Проверено на PolyStrata с `strata-poly.exe` (poly.13), модель Qwen4-35B-A3B Unbound IQ4_XS, Windows PowerShell 5.1/10/11. На других форках и версиях API гарантий нет: отсутствующие поля деградируют до `—`.
- Проект не является официальным продуктом PolyStrata; название и ссылка на оригинальный [репозиторий PolyStrata](https://github.com/simplexai-labs/PolyStrata) использованы для указания совместимости.

## Лицензия

[MIT](LICENSE). Используйте, меняйте и распространяйте; пожалуйста, сохраняйте файл лицензии.

---

### English summary

**PolyStrata Overlay** is a compact, translucent, always-on-top Windows desktop widget for the local [PolyStrata](https://github.com/simplexai-labs/PolyStrata) inference server. It is a single Windows PowerShell 5.1/WPF script with no third-party runtime dependencies: it polls the public JSON API (`GET /metrics`, fallback `GET /v1/status`) and renders decode/prefill tokens per second, prompt-cache reuse, VRAM expert-cache occupancy, reserved VRAM, draft acceptance, queue and hardware stats. It is deliberately narrow: a zero-install overlay for PolyStrata's MoE/turbo internals on 8 GB cards, not a multi-engine dashboard. Configure via an untracked `overlay.config.json`; keep API keys in the `POLYSTRATA_API_KEY` environment variable or let it read `api_key` from the server's own JSON config. MIT licensed. See `tests/smoke.ps1` for a headless mock-server smoke test.
