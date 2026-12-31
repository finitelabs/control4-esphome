# Contributing to control4-esphome

## Project Structure

This project uses [Copier](https://copier.readthedocs.io/) to manage shared
infrastructure across multiple Control4 driver repositories. Shared code lives
in a [template repo](https://github.com/finitelabs/control4-driver-template) and
is synced into each driver project.

### What's Managed by the Template

These files are owned by the template and **should not be edited directly** in
this repo. Change them in the
[template repo](https://github.com/finitelabs/control4-driver-template) instead,
then pull the change in with `copier update`.

**Build tooling:**

- `Makefile`: build, format, docs, package, and clean targets
- `.github/workflows/build.yml`: CI build and packaging
- `.github/workflows/release.yml`: tagged GitHub releases. The updater offers a
  release only when its tag's date is later than the installed driver's version,
  so give each release a later date than the last; `make next-tag` prints the
  next one, and `make next-tag PRE=1` the next pre-release. A suffixed tag such
  as `v20260918-rc1` publishes as a pre-release, which only drivers on the
  Prerelease update channel pick up. Title the pull request that dates the
  changelog `release: vYYYYMMDD` (case and the colon don't matter):
  `.github/workflows/label-release-pr.yml` then labels it `skip-release-notes`,
  which `.github/release.yml` leaves out of the generated release notes. It
  labels a template update the same way: a title like
  `chore: copier update to template vX.Y.Z`, or any pull request opened with a
  change to `_commit` in `.copier-answers.yml`. So keep a template update in a
  pull request of its own, or the changes riding along with it drop out of the
  notes too; if one does ride along, remove the label and it stays off. Adding
  that label by hand leaves any other pull request out of the notes too
- `.github/workflows/stale.yml`: pings inactive issues, then closes them (see
  [Stale Issues](#stale-issues))

**Common libraries (`src/lib/`):**

- `bindings.lua`: binding management
- `companions.lua`: gives each of a hub driver's bindings a companion driver,
  one at a time: the one it had, a spare, or a new one, named, shown in its own
  room and given this driver's update settings; records the devices set up, so
  each is set up once (see
  [Adding Companion Drivers](#adding-companion-drivers))
- `conditionals.lua`: conditional/programming UI management; gives each one a
  `sort_order`
- `diagnostics.lua`: Cloud Monitoring, a DriverCentral build's reports of its
  memory use and errors (see [Cloud Monitoring](#cloud-monitoring))
- `driver-filenames.lua`: every `.c4z` the repo builds, written in by the build
- `drivercentral.lua`: the DriverCentral product, its cloud client and the
  license gate (see [The License Gate](#the-license-gate))
- `embedded.lua`: installs the drivers a host embeds in its package, from a list
  the build writes from the `embedded_drivers` answer
- `events.lua`: event firing and management
- `http.lua`: HTTP client wrapper
- `logging.lua`: structured logging with configurable levels, the Log Level
  property's list and the drivers-common-public dumps (see
  [Log Level](#log-level))
- `lru.lua`: LRU cache utility
- `persist.lua`: persistent storage abstraction
- `proxy-capabilities.lua`: reads what `driver.xml` declares for the driver's
  proxy
- `redact.lua`: masks credentials in log lines below Ultra and in diagnostics
  reports
- `support-code.lua`: the Support Code that opens a DriverCentral build's Lua
  window (see [The Support Code](#the-support-code))
- `update-settings.lua`: keeps Automatic Updates and Update Channel the same on
  every item of the drivers the repo builds, in DriverCentral and OSS builds. A
  driver's Reset Driver leaves both as they are
- `utils.lua`: general utilities (XML, device queries, table helpers, type
  coercion)
- `values.lua`: value parsing, coercion, and formatting
- `variable-listeners.lua`: listens to other devices' variables, and listens
  again when their driver updates
- `light.lua` and `light/`: the Light V2 library, which a light driver is an
  adapter over (see [Writing a Light Driver](#writing-a-light-driver))
- `blind.lua`: the blind proxy library, which a shade driver is an adapter over
- `thermostat.lua` and `thermostat/`: the thermostatV2 library, which a
  thermostat driver is an adapter over (see
  [Writing a Thermostat Driver](#writing-a-thermostat-driver))
- `github-updater.lua`: GitHub Releases self-updater (OSS builds)

**Vendor libraries (`vendor/`):**

- `JSON.lua`: JSON encoder/decoder
- `deferred.lua`: promises/deferred implementation
- `drivers-common-public/`: Control4's official shared libraries
- `xml/`: XML parser (xml2lua)
- `cloud-client-byte.lua`: DriverCentral cloud licensing
- `version.lua`: semver comparison (used by github-updater)
- `bitn.lua`: bit manipulation library
- `crypto.lua`: cryptographic primitives (core build; requires `bitn`)
- `bthome.lua`: BTHome protocol support
- `noiseprotocol.lua`: Noise Protocol encryption
- `protobuf.lua`: Protocol Buffers

**Tools (`tools/`):**

- `preprocess.py`: C-style `#ifdef`/`#ifndef` preprocessor for Lua, XML, and
  Markdown
- `docs.py`: documentation generation (Markdown -> HTML -> PDF, plus README) and
  the Markdown formatting `make fmt` runs
- `globals.py`: the `make check` step that fails when a build reads a global an
  `#ifdef`/`#ifndef` branch took away, such as a `local function` inside
  `--#ifndef DRIVERCENTRAL` that shared code calls. The tests load the source
  with every branch in, so they can't see it.
- `globals.lua`: reads the globals out of each Lua file for `globals.py`
- `package.py`: packaging helpers (driver.xml stamping, zip bundling)
- `deps.py`: build preflight, checks the `.venv` against `requirements.txt`
- `gen-squishy.lua`: auto-generates squishy files from driver.c4zproj
- `check-loads.lua`: `make package` fails a driver whose squished Lua requires a
  module it doesn't bundle, which would fail on the controller at load or at
  start-up
- `github-markdown.css`: vendored stylesheet for the rendered docs
- `github-setup`: checks the GitHub repo against the standard settings and
  prints the drift; `--apply` fixes it
- `icons.py`: `make icons`, which exports the icons from the repo's Sketch file
- `support_code.py`: `make support-code`, which prints the day's Support Code
- `test_globals.py`, `test_package.py`, `test_preprocess.py` and
  `test_support_code.py`: these tools' tests, which `make test` runs

**Other:**

- `.gitignore`, `LICENSE`, `CONTRIBUTING.md`
- `requirements.txt`, the build-time Python dependency list
- `test/testlib.lua`, `test/c4_fixtures.lua`, `test/c4_shim.lua`,
  `test/run_test.sh`, `test/driver_restores_probe.lua`,
  `test/values_harness.lua`, `test/variable_fake.lua`, and the `test/test_*.lua`
  suites covering shared code
- `test/dc_cloud.lua`, a fake DriverCentral Cloud driver
- `test/light_proxy_fake.lua`, `test/light_rig.lua`, `test/light_group_rig.lua`,
  `test/light_drivers.lua`, `test/light_conformance.lua`,
  `test/test_light_conformance.lua`, `test/light_contract_cases.lua` and
  `test/light_setup/`, the Light V2 conformance kit
- `test/blind_rig.lua`, `test/blind_fake_proxy.lua` and
  `test/test_blind_proxy.lua`, the blind library's tests
- `test/thermostat_proxy_fake.lua`, `test/thermostat_rig.lua`,
  `test/thermostat_drivers.lua`, `test/thermostat_conformance.lua` and
  `test/test_thermostat_conformance.lua`, the thermostatV2 conformance kit
- `.copier-answers.yml`, which Copier maintains; never edit it by hand

### What's Driver-Specific (Yours to Edit)

- `src/constants.lua`: driver-specific constants
- `drivers/*/driver.lua`: main driver logic
- `drivers/*/driver.xml`: driver XML configuration
- `drivers/*/driver.c4zproj`: driver packaging manifest
- `drivers/*/www/`: documentation and icons
- `CHANGELOG.md`, seeded by the template on first render and left alone after
  that
- `resources/drivercentral/`: the DriverCentral listing, seeded once. Besides
  the banners and photos it holds `description.md`, the listing's description.
  It starts from the docs' Overview and Features, written to sell the driver
  rather than document it. Its first image is the facts strip, uploaded through
  DriverCentral's description editor, which gives the URL for its `src`
- Any additional `src/` modules specific to this driver
- Any additional `vendor/` libraries specific to this driver
- `test/` suites written for this driver, and the local support files they
  require (`test/c4_local.lua`, `test/<prefix>_fixtures.lua`)

`README.md` is in neither list: it is **generated**. `make build` rewrites it
from the driver's `www/documentation/index.md`, so edit the source doc, not the
README.

Start every `CHANGELOG.md` bullet with its section's word, as in "Added ...",
"Changed X to do Y", "Fixed ..." and "Removed ...". Write it as one plain
past-tense sentence about what an installer sets up, uses or sees change.

Driver docs can use GitHub's alerts: a quote whose first line is `[!NOTE]`,
`[!TIP]`, `[!IMPORTANT]`, `[!WARNING]` or `[!CAUTION]`. The README, the HTML doc
and the PDF all show them as GitHub does. The marker goes alone on its line, and
the quote must not sit inside a list or another quote; otherwise it stays a
plain quote that shows the marker.

Images that every driver's docs share, the Finite Labs logo
(`finite-labs-logo.png`) and `check-drivers.png` (the DriverCentral Cloud
driver's Check Drivers action), ship with the template in
`resources/documentation/images/`. A doc that links `./images/<name>` and has no
copy of its own gets the template's at build time, so a driver's `images/` holds
only its own.

## Updating Shared Code

Copier is only needed for this occasional sync. It is **not** a build dependency
and is intentionally not installed by `make init`, so run it without installing
anything:

```bash
uvx copier update --trust        # using uv (https://docs.astral.sh/uv/)
# or:
pipx run copier update --trust   # using pipx
```

Copier shows diffs for any files that changed and lets you resolve conflicts. It
tracks which template version you're on via the `.copier-answers.yml` file
(committed to the repo). To update every driver repo, run the same command in
each one.

## Stale Issues

`.github/workflows/stale.yml` pings an issue that has gone quiet, then closes
it, unless an exempt author opened it. Four copier questions control it:

- `stale_issues`: turns it on. When false, neither the workflow nor this section
  is rendered.
- `stale_exempt_authors` (default empty): space-separated GitHub logins whose
  issues are left alone. Empty exempts no one, and a bot that is not listed is
  treated like anyone else. List a GitHub App as `name[bot]`, the form the issue
  event and the REST API give. `gh issue list --json author` shows the same app
  as `app/name` and GraphQL as `name`, and neither matches.
- `stale_days` (default 30): days without activity before the ping.
- `stale_close_days` (default 14): days after the ping, still without activity,
  before the issue is closed as not planned.

To change one, run `uvx copier update --trust --data '<question>=<value>'`.

When an issue is opened or reopened and its author is not on the list, the
workflow labels it `external`, creating the label if the repo lacks it. A daily
run of `actions/stale` looks only at issues with that label: after `stale_days`
it labels the issue `Stale` and comments, and `stale_close_days` later it closes
it. A comment or any other update removes `Stale` and restarts the clock. Pull
requests are never touched. An issue opened with a workflow's `GITHUB_TOKEN`
starts no workflow, so it is never labeled.

The list is checked only when an issue is opened or reopened. Changing it leaves
existing labels as they are, and issues opened before the workflow was turned on
have none. Add or remove `external` by hand to put an issue on the clock or take
it off; reopening the issue checks the list again.

GitHub disables scheduled workflows in a public repository after 60 days without
activity in it. Re-enable this one from the Actions tab.

In this repo:

- Ping after 30 days without activity
- Close 14 days after the ping
- Exempt authors:
  - `derek-miller`
  - `svc-finitelabs[bot]`

## Build System

This project uses `make` for build orchestration. All tooling is Python (in a
local `.venv`) plus a few standalone binaries, with no Node/npm. A repo that
adds Node tooling of its own pins the version in `.node-version`, which nodenv
reads locally and the Build workflow sets up in CI.

### Prerequisites

- Python 3.9+ (docs, formatters, preprocess, and driverpackager)
- Git, since `make init` clones the driverpackager into `dist/`
- [LuaJIT](https://luajit.org/) (`brew install luajit`) to run
  `tools/gen-squishy.lua` and the tests
- [stylua](https://github.com/JohnnyMorganz/StyLua) (`brew install stylua`), the
  Lua formatter
- [Pango](https://gtk.org/) (`brew install pango`), WeasyPrint's PDF rendering
  engine
- `swig` and OpenSSL headers (`brew install swig openssl`), which M2Crypto
  compiles against

`make init` creates the `.venv`, installs everything in `requirements.txt`
(WeasyPrint, markdown-it-py, mdit-py-plugins, Pygments, mdformat, black, and the
driverpackager's M2Crypto + lxml), and clones the driverpackager into
`dist/driverpackager`. It is safe (and cheap) to re-run: the install is keyed on
`requirements.txt`, so a template update that adds a dependency reinstalls on
the next `make init` or `make build` rather than leaving the existing `.venv`
stale.

### Common Commands

```bash
make help          # List every pipeline step, plus init/build/fmt/clean
make init          # Install all dependencies (safe to re-run)
make check-deps    # Install if needed, then verify .venv matches requirements.txt
make build         # Full build, from clean through zip (see Build Pipeline)
make build-nodocs  # Build without generating docs
make verify        # After a build, check what CI checks after one
make test          # Run test/test_*.lua, tools/test_*.py and test/*.test.mjs
make support-code  # Print today's Support Code (see The Support Code)
make dc-release    # Download the newest release's DriverCentral upload (TAG=v... for another)
make fmt           # Format all code (Lua, Python, Markdown)
make check         # Assert formatting, docs list spacing, per-build globals, build secrets and conditional sort_order, as CI does
make clean         # Remove build artifacts and dist/ (including driverpackager)
make clean-all     # Remove everything (build artifacts, dist, deps, venv)
```

Every step in the pipeline below is also a target of its own, and `make help`
lists them all. The sub-targets those steps delegate to (`fmt-lua`, `fmt-py`,
`fmt-md`, `docs-html`, `docs-pdf`, `docs-readme`, `update-xml-version`,
`update-xml-modified`) are real targets too, but carry no `##` annotation, so
`make help` does not print them. Note that the later steps read `build/`:
`make docs` pulls in `preprocess` itself, but `make package` and `make zip` fail
on a clean tree until something has populated `build/`.

### Build Pipeline

`make build` runs these in order, starting from a cleaned `build/`:

1. **Format**: stylua (Lua), black (Python), mdformat (Markdown)
1. **Preprocess**: resolve `#ifdef`/`#ifndef` directives per distribution. In
   Markdown, where a removed directive sat between two list items, the list
   keeps its own spacing; `make check` fails on a built list spaced unevenly
1. **Generate squishy**: create squish manifests from .c4zproj files
1. **Update driver.xml**: stamp version date and modified timestamp
1. **Generate docs**: Markdown -> HTML -> PDF, plus README and DriverCentral's
   Revisions
1. **Package**: run driverpackager to create .c4z files
1. **Zip**: bundle the c4z and docs folders per distribution

The driver.xml step stamps today's date as the version unless `DRIVER_VERSION`
is set. On a tag build CI sets it to the tag's date, so the tag must be
`vYYYYMMDD` or `vYYYYMMDD-suffix` or the build fails.

A repo with no driver yet (no `drivers/*/driver.xml`) builds and verifies
nothing, and CI uploads nothing, so a new repo's first pull request goes green.

Each distribution's outputs are grouped by type under `dist/<distribution>/`:
`c4z/` (packaged drivers), `docs/` (generated PDFs) and `source/` (the squished
per-driver Lua). `<repo>.zip` sits alongside them and contains `c4z/` and
`docs/` only: `source/` is the driver's unencrypted Lua, which an encrypted
driver must not ship.

A document beside the drivers' own, such as a homeowner guide, goes in
`documentation/<name>.md` and is listed in `Makefile.local`, with its title:

```make
EXTRA_DOCS := homeowner-guide
EXTRA_DOC_TITLE_homeowner-guide := Example Homeowner Guide
```

`make docs` builds it after the preprocessor, so `#ifdef DRIVERCENTRAL` works in
it, into `docs/Example Homeowner Guide.pdf` in each distribution. The zip and
the release carry it with the drivers' PDFs. It ships in no `.c4z`.

`dist/drivercentral/listing/` holds what a DriverCentral upload needs beyond the
zip and the PDFs. `description.html` is the listing's description, made from
`description.md` in `resources/drivercentral/`. `revisions.html` is the
Revisions tab, every released `CHANGELOG.md` section as the DriverCentral build
shows it. The product card, the banners and the listing photos are copied from
`resources/drivercentral/`. A tag build's drivercentral CI artifact is the whole
upload. `make dc-release` downloads the newest release's into
`dist/release/<tag>/`, or another's with `TAG=v20261111`, from the Build run of
the tag's push, or of a manual run on the tag, and stops if any `.c4z` in it is
not encrypted. It needs the GitHub CLI, signed in. When the artifact has
expired, run the Build workflow on the tag again from the Actions tab.

While `description.md` still has `FACTS-STRIP-URL` for the facts strip,
`description.html` leaves the strip out and the build prints a warning. Upload
`banners/facts-strip-1200x68.png` through DriverCentral's description editor and
put the URL it gives in its place.

Step 1 rewrites tracked files in place. Formatting covers `tools/*.py`, all Lua
under `drivers/`, `src/`, `test/`, `tools/` and `vendor/`, and every Markdown
file at the repo root, under `documentation/`, and under
`drivers/*/www/documentation/`, so it reformats this file, the driver docs you
author, and the generated `README.md` too. CI fails the build if it finishes
with a dirty tree, so build on a clean checkout and commit whatever the
formatter changes.

After the build CI runs `make verify`, which runs the same locally: every
distribution made a PDF (`verify-pdfs`), every `.c4z` is at `DRIVER_VERSION`
when one is given (`verify-version`; CI gives the tag's version on a tag build),
and the tree is clean (`verify-clean`).

### Distributions

A repo builds two distributions by default, each its own set of `.c4z` files
with code paths selected by `#ifdef` directives: `drivercentral`, which defines
`DRIVERCENTRAL`, and `oss`, which defines `OSS`. A repo that doesn't ship to
DriverCentral sets `DISTRIBUTIONS := oss` in `Makefile.local`, which
`copier update` never touches. That is the one supported narrowing: the build
then makes only `oss`, with no DriverCentral listing and nothing under
`dist/drivercentral`, so CI uploads only the `oss` artifact. `oss` can't be
dropped, since releases are built from it, and a build whose `DISTRIBUTIONS`
leaves it out stops with an error.

The DriverCentral build reports to DriverCentral as the product named by the
`dc_pid` answer in `.copier-answers.yml`. It is 0 until the product exists in
DriverCentral's vendor panel. Setting it and running `copier update` is all a
repo needs before its first DriverCentral upload.

Every DriverCentral build is packaged encrypted, `encryption="2"` on each
driver's `<script>`, and `make package` deletes its plain-text
`dist/<build>/source`: a sold driver's Lua, its license check included, never
ships or uploads readable. Only `driver.lua` is encrypted, so any other file a
driver loads from its `.c4z` stays readable. An `oss` build is encrypted only
when it substitutes a build secret.

The repo is under the GNU AGPL-3.0, and its copyright notices say so: each
`driver.xml`'s `<copyright>` and the first line of each driver's documentation
read `Copyright <year> <holder>. Licensed under the GNU AGPL-3.0.` The `oss`
build keeps them and ships `LICENSE` at the root of every `.c4z`. The
DriverCentral edition is licensed separately, so its build ends each notice
`All rights reserved.` in place of the AGPL and ships no `LICENSE`.
`make package` fails an `oss` package without the license or a `<copyright>`
that names it, and a DriverCentral package with any file that names the AGPL.

## Writing Tests

A test is a plain Lua script in `test/`, named `test_*.lua`, run by `make test`
or `./test/run_test.sh test_something.lua`. There is one convention, and every
suite in this repo follows it.

```lua
local T = require("testlib")

T.section("What is under test")
T.eq("the name of the case", got, want)

T.finish()
```

Three shared modules, split by what they depend on:

- **`testlib.lua`** is the harness: assertions, grouping, and the pass/fail
  pipeline. Plain Lua, no Control4 in it. Always required.
- **`c4_shim.lua`** mocks the Control4 `C4:*` environment. `make test` and
  `run_test.sh` preload it, so a suite that drives driver code gets it for free.
- **`c4_fixtures.lua`** holds the reusable C4 seams built on the shim. Require
  it only when you need one.

### Assertions

Assertions accumulate rather than throw, so one run reports every failure
instead of stopping at the first. Each takes the case name first.

| Call                                     | Passes when                                           |
| ---------------------------------------- | ----------------------------------------------------- |
| `T.check(name, ok, detail)`              | `ok` is truthy; the base the others build on          |
| `T.eq(name, got, want)`                  | `got` equals `want`, comparing tables by value        |
| `T.neq(name, got, unwanted)`             | `got` differs from `unwanted`                         |
| `T.truthy(name, v)` / `T.falsy(name, v)` | `v` is / is not truthy                                |
| `T.contains(name, haystack, needle)`     | `needle` occurs in `haystack`                         |
| `T.excludes(name, haystack, needle)`     | `needle` does not occur                               |
| `T.raises(name, fn, expected)`           | `fn` throws, and the message holds `expected`         |
| `T.raisesAt(name, fn)`                   | `fn` throws with the error blamed on the calling file |

`T.excludes` is the one to reach for when the point is that a secret never
reaches the output, because it reports the offending text on failure.

Supporting calls: `T.section(name)` starts a numbered group, `T.capture(fn)`
runs `fn` with `print` collected and returns `ok, err, output`, and
`T.unload(pattern, ...)` drops matching `package.loaded` entries so the next
`require` rebuilds whatever the module caches.

### Ending a test

`T.finish()` prints the summary and sets the exit code. Do not keep your own
`pass`/`fail` counters, print your own summary, or call `os.exit` yourself.

### C4 fixtures

`c4_fixtures.lua` carries the seams that need the shim:

- `F.withShim(opts, body)` reloads the shim with luasocket forced present or
  absent and restores every global afterwards. With `{ luasocket = true }`,
  `body` gets a clock whose `advance(seconds)` moves time forward and fires
  whatever came due. Returns `ok, err`.
- `F.captureTcpClient()` swaps in a `C4:CreateTCPClient` that records every
  write and completes the connect synchronously. Read `.writes`, then
  `.restore()`.
- `F.dofileBuild(path, build)` runs a Lua file as the `"drivercentral"` or
  `"oss"` build compiles it, with its `#ifdef` blocks applied. A driver loaded
  raw runs every arm.
- `F.virtualClock(opts)` runs `C4:SetTimer` and `C4:GetTime` on a virtual clock,
  so a test plays minutes of timers at once and in a fixed order. Drive it with
  `run(ms)` and `at(ms, fn)`, read `now()` and `errors` (what a timer or promise
  callback threw), then `restore()`.
- `F.repoRoot()` is the repo's root. `F.seedProperties(xml)` sets `Properties`
  to each default a `driver.xml` declares, and `F.answerConfig(xml)` answers the
  version reads from it, so a driver loads as it does on a controller.

### Persisted values

As on a controller, a `C4:PersistSetValue` reads back only once it lands, about
50 ms after the call, and until then `C4:PersistGetValue` answers what the store
held. A delete reads back at once, and a write still waiting lands after it. A
value written encrypted reads back only with the encrypted flag, so a suite that
seeds or reads such a key passes the flag the driver does.

The shim lands a write when it moves time on: `ShimFireTimers` lands every write
made before it, `C4:ProcessTimers` each one 50 ms old by its clock, and
`ShimUpdateDriver` and `ShimRestartDirector` all of them. A suite that calls
into the driver itself calls `ShimPersistLand()` where one call ends and the
next begins, such as before a reload, and before it reads what was stored. A
suite that needs a write read back at once calls `ShimPersistLater(false)`.

### Timers and HTTP

`ShimFireTimers()` fires every pending timer at once, whatever its delay. Given
`SetTimer` names, as in `ShimFireTimers("UpdateCheck")`, it fires only those, so
an hour-long timer such as the Support Code's stays armed and the checks after
it still see trace output.

`C4:url()` starts a transfer that never answers, as to a host that is not there,
and the driver's model and version read as `Example Driver` and `1`, so a
request's User-Agent builds. A suite that needs an answer replaces `C4.url`.

### Driver-local test support

Support code specific to this driver stays in this repo. Two files mirror the
shared pair above, split by what the code is *about*:

- **`test/c4_local.lua`** for environment seams: a `C4:*` method, or a bare
  global the driver code calls, that the shim does not provide. Reach for this
  instead of adding to `c4_shim.lua`, which the template owns, so anything local
  in there becomes merge surface on every `copier update`.
- **`test/<prefix>_fixtures.lua`** for domain fixtures: mocks shaped like this
  driver's own protocol or API, parallel to `c4_fixtures.lua`. Use a short
  prefix taken from the driver name.

Both `require("c4_shim")` and build on the C4 environment rather than replacing
it. Neither runner needs telling about them: `make test` collects only
`test_*.lua`, and both put `test/` on `LUA_PATH`, so `require("c4_local")`
resolves on its own.

Promote either one into the template only once a second driver needs it.

### Library restores

A library a driver owes a call at start names, in its `RESTORE` field, that call
and the init it belongs in. `lib.values` and `lib.bindings` want
`restoreValues()` and `restoreBindings()` in `OnDriverInit`, `lib.events` wants
`restoreEvents()` in `OnDriverLateInit`, and `lib.companions` and `lib.embedded`
want `begin(known)` and `install()` there too.

`test/test_driver_restores.lua` holds every driver to them. For each
`drivers/*/driver.lua`, `test/driver_restores_probe.lua` loads the OSS build in
a fresh process and runs `OnDriverInit`, then `OnDriverLateInit`. A driver fails
when its code loads one of these libraries and doesn't call its restore in that
init. A driver that loads none owes none. A new library that keeps saved state
declares its own `RESTORE`, and the test covers it with no list to update.

## Adding Companion Drivers

A hub driver gives each device it finds a companion driver with
`lib.companions`. Each need names the binding, the companion's driver file and
consumer binding, its class and name, and a `key`: a string naming the device or
part it is for, the same at every start and different for each need.

- `companions:setupNew(needs)` is what the driver runs by itself, once a device
  list is complete. It sets up only the needs whose key isn't recorded yet, so a
  device gets a companion once. A companion the integrator deletes is not added
  again by itself.
- `companions:setup(needs)` is the driver's action: every need gets a companion,
  and a binding that has one is left alone.
- Each need whose binding a run keeps or binds is recorded, by either. One that
  failed, whose file is missing, or that `wanted` turned down, is not, so the
  next `setupNew` tries it again. A companion whose add answered after setup
  gave up on it is recorded by the next run, which finds it kept.
- Neither runs while another setup does: the second is rejected.

Every driver that loads `lib.companions` calls `companions:begin(known)` at
every start, from `OnDriverLateInit`, before any other call to it. The library
restores test fails a driver that never calls it, and `setupNew` is rejected
until it has run. Only the first call does anything, and only it starts the
record: until then nothing is recorded. It records `known`, the keys of the
devices the item already has, read from what persists, such as its bindings or a
record the driver kept itself, never from the network. An item updated from a
version with no record has its devices set up already, by hand or not at all,
and so an update adds nothing. A new item has no devices yet and records none. A
reboot, a restored project or a file replaced in Composer finds the record kept,
so none of them adds anything either.

```lua
function OnDriverLateInit()
  companions:begin(knownDeviceKeys())
end
```

- `companions:markDone(keys)` records devices with no need, such as one whose
  companion another driver has.
- `companions:forget(keys)` lets `setupNew` set devices up again, as when a
  device's connection goes and comes back. A device forgotten while a setup runs
  stays forgotten when it ends, as with `forgetAll` and `reset`.
- `companions:forgetAll()`, for another device in the same item, forgets every
  device but not the companions, so one left bound to nothing is bound again.
- `companions.roomNamed(name)` gives the room a device's name names, as "Master
  Bathroom" for "Master Bathroom Floor", by whole words, for a need's `room`. It
  answers nil when no room's name is in it, and the need goes in the driver's
  own room.
- `companions:markGone(gone, suffix)` renames the companion on each binding
  whose device is gone, with `suffix` added, so the integrator can find it and
  delete it, and takes the suffix off one whose device is back.
- `companions:reset()`, for Reset Driver, which deletes the bindings, forgets
  both and ends a setup under way, which resolves with `stopped`. A setup can
  start straight after, and runs again for every device. A companion whose add
  was under way at the reset stays in the project bound to nothing, for a later
  setup's spares or the integrator to delete.

## Writing a Light Driver

`src/lib/light.lua` owns the Light V2 proxy and the Button Links: their commands
and notifications, presets, on modes, Dim-To-Warm, scenes, fades, and what the
proxy is told. `src/lib/light/types.lua` is the contract: what a driver gives
the library and what it gets back. A light driver gives it four things:

- A profile, once: what `driver.xml` can't hold. That is the API, the proxy
  binding, the Button Link bindings, whether the light is known, and, for a
  light that is not known, its color and color temperature. `driver.xml`
  declares every other light capability itself, as it ships.
- An adapter with `send`, `refresh` and `show`: it puts each command on its
  transport, asks the device for its whole state, and mirrors what the proxy
  shows on a device page.
- `light:declare(device)` on each connection, before its first report: what this
  device can do, how it fades, and how its reports behave.
- `light:report(report)` for every device state, and `light:lost()` when the
  connection goes.

`Light.new(adapter, profile)` runs once, at the driver chunk's top level.
`light:start()` runs in `OnDriverLateInit`, and `light:reset()` from Reset
Driver.

The library reads `driver.xml`'s capabilities from its proxy the first time it
needs them, and holds them to its checks: each capability the light needs must
be there with its value, and a wrong one is logged. The conformance run below
loads every light `driver.xml` through the same checks, so a bad edit fails
`make test`.

`test/test_light_conformance.lua` proves each light driver over the repo's own
`test/light_rigs.lua`, written to the rig interface in `test/light_rig.lua`.
Each rig loads its driver as it ships and fakes only its transport, and the
cases in `test/light_conformance.lua` judge what a fake proxy
(`test/light_proxy_fake.lua`) is told and where the device ends. A light group
driver's rig is `test/light_group_rig.lua`'s `rig(name, property)`: two fake
member lights behind the group as it ships. A repo with no light driver and no
rigs passes with a note.

`test/light_contract_cases.lua` holds named scenarios with the exact commands
the library sends an adapter for each. An adapter's own wire test feeds those
commands to its `send` and checks what goes on the wire.

The library, its kit and its cases are the template's: a change to them goes to
the template, where its own tests and fuzzer run, and reaches each repo at its
next `copier update`.

## Writing a Thermostat Driver

`src/lib/thermostat.lua` owns the thermostatV2 proxy and its sensor bindings:
the commands and notifications, the display scale, setpoint rounding and
deadband, holds, presets and the preset schedule, a weekly schedule the device
keeps, Extras, and what the proxy is told. `src/lib/thermostat/types.lua` is the
contract: what a driver gives the library and what it gets back. A thermostat
driver gives it four things:

- A profile, once: what `driver.xml` can't hold. That is the API, the proxy
  binding, the output and remote sensor bindings, further setpoint models, the
  hold type, custom fan and humidity modes, the humidity dial and the driver's
  own Extras sections. `driver.xml` declares every other thermostat capability
  itself, as it ships.
- An adapter with `send` and `refresh`: it puts each command on its transport
  and asks the device for its whole state.
- `thermostat:declare(device)` on each connection, before its first report: what
  this device can do.
- `thermostat:report(report)` for every device state, and `thermostat:lost()`
  when the connection goes.

A device takes `driver.xml`'s setpoint model, ranges and mode lists unless it
declares its own, so each is written once.

A `driver.xml` with `has_temperature` False and `has_humidity` True is a
humidity-only proxy: it declares no temperature setpoint or binding, and the
proxy hears no HVAC or hold list, can't change scale and holds no temperature.

Navigator always opens a thermostat proxy on its temperature dial, and a driver
can't open it on the humidity page or hide the temperature tab, so a
humidity-only proxy opens on a dial that shows dashes.
`misreportHumidityAsTemperature` exists for compatibility with existing
humidifier drivers that already put the humidity on that dial. With it true in
the profile, the library shows the current humidity there while connected: it
turns on `HAS_TEMPERATURE`, tells the humidity as the proxy's temperature,
tagged in the project's scale, and tells the proxy that scale.

Turning it on misreports the humidity as a temperature everywhere the proxy
keeps one. The proxy's temperature variables carry it: the project scale's
carries the percent, and the other scale's carries that number converted, so 40%
is 40 F and 4.4 C on a Fahrenheit project. The proxy's temperature events fire
on it, its temperature conditions test it, and any driver reading those
variables gets it. The humidity still reaches the proxy as `HUMIDITY_CHANGED`,
so its humidity variables, events and conditions stay correct: write programming
and other drivers against those, not the temperature ones.
`misreportHumidityAsTemperature` is ignored, and logged, on any other proxy.

With `customHumidityModes` true, a device's own `humidityModes` replace
`driver.xml`'s `humidity_modes`, as `customFanModes` does for fans; without it,
a mode beyond `driver.xml`'s is dropped and logged.

A device's `humidity.step` (a whole percent, default 1) is its humidity
setpoints' step.

Controls that belong to the driver rather than a device, an account's sign-in
for one, go in the profile's `extras` as a list of sections, with `has_extras`
True in `driver.xml`. They show from `thermostat:start()` on, connected or not,
ahead of any device's sections, and an action on one reaches `send` as an
`extra` command even while the thermostat is not connected.
`thermostat:show({ extras, hidden, message })` sets their values and the banner
at any time, and never makes the thermostat connected.

`Thermostat.new(adapter, profile)` runs once, at the driver chunk's top level.
`thermostat:start()` runs in `OnDriverLateInit`, and `thermostat:reset()` from
Reset Driver. A driver that gets its device over a connection calls
`thermostat:bound()` when that is bound, so nothing the last device reported is
told as the new one's. Every temperature the library takes or gives is in
degrees Celsius. A device whose own unit is Fahrenheit declares
`reportScale = "F"`, so the proxy is told its readings and setpoints in
Fahrenheit, to two decimals rather than the display's resolution, and converts
them once.

A room uses a thermostat through two connections of its own, Temperature and
Temperature Control. A thermostat driver declares its end of both in
`driver.xml`'s `<connections>`, beside the proxy's, so a room can use it as its
own thermostat. A driver for a floor sensor leaves it out, since a room would
show the floor's temperature as its own:

```xml
<connection>
  <id>7000</id>
  <facing>6</facing>
  <connectionname>Selection</connectionname>
  <type>7</type>
  <consumer>False</consumer>
  <audiosource>False</audiosource>
  <videosource>False</videosource>
  <linelevel>False</linelevel>
  <classes>
    <class>
      <autobind>True</autobind>
      <classname>TEMPERATURE</classname>
    </class>
    <class>
      <autobind>True</autobind>
      <classname>TEMPERATURE_CONTROL</classname>
    </class>
  </classes>
</connection>
```

When a thermostat is added, every room that has none is connected to it, and
every room's Navigators show it. An item added before its driver declared the
connection gets it at the controller's next reboot after the update, not at the
update. No room is connected to it then, so connect one by hand.

`lib.companions` leaves a thermostat it adds like that: setup hides nothing in
any room and frees no room's connection. A thermostat driver has an action that
keeps it to the room it is in now. It shows the thermostat there only, connects
it to no other room, and connects that room to it when the room has no
thermostat. A thermostat without the room connection, as one that reads a floor,
is only shown there, and the action says no room uses it:

```xml
<action>
  <name>Show Only in This Room</name>
  <command>Show_Only_in_This_Room</command>
</action>
```

```lua
--- Shows the thermostat only in the room it is in, and connects it to that room alone.
function EC.Show_Only_in_This_Room()
  log:trace("EC.Show_Only_in_This_Room()")
  KeepOnlyInThisRoom()
end
```

The library reads `driver.xml`'s capabilities from its proxy the first time it
needs them, and holds them to its checks: each capability the thermostat needs
must be there with its value, and a wrong one is logged. The conformance run
below loads every thermostat `driver.xml` through the same checks, so a bad edit
fails `make test`.

`test/test_thermostat_conformance.lua` proves each thermostat driver over the
repo's own `test/thermostat_rigs.lua`, written to the rig interface in
`test/thermostat_rig.lua`. Each rig loads its driver as it ships and fakes only
its transport, and the cases in `test/thermostat_conformance.lua` judge what a
fake proxy (`test/thermostat_proxy_fake.lua`) is told and where the device ends.
A repo with no thermostat driver and no rigs passes with a note.

The library, its kit and its cases are the template's: a change to them goes to
the template, where its own tests run, and reaches each repo at its next
`copier update`.

### Tools tests

`make test` also runs each `tools/test_*.py` with `python3`. These test the
Python tools in `tools/` with the standard library's `unittest` and need no
`.venv`.

### Page tests

A repo whose pages have JavaScript of their own can test it with Node's
`node:test`, in `test/*.test.mjs` files. `make test` runs them all with
`node --test` after the Lua and tools tests, and a repo with any of them pins
its Node version in `.node-version`. The Build workflow sets up that version
before `make test`.

## Preprocessor Directives

The `tools/preprocess.py` script supports C-style conditional compilation. It
walks every file in the build tree and matches four comment styles: Lua (`--#`),
XML and Markdown (`<!-- # -->`), C and JavaScript (`// #`), and bare `#`
directives with no comment prefix.

```lua
--#ifdef DRIVERCENTRAL
local supportCode = require("lib.support-code")
--#else
DRIVER_GITHUB_REPO = "finitelabs/control4-esphome"
--#endif
```

```xml
<!-- #ifdef DRIVERCENTRAL -->
<Driver type="c4z" name="driver_dc" squishLua="true">
<!-- #else -->
<Driver type="c4z" name="driver" squishLua="true">
<!-- #endif -->
```

It also resolves `<!-- #embed-changelog -->`, which splices `CHANGELOG.md` into
the generated documentation, and `<!-- #embed <path> -->`, which splices the
file at `<path>`, relative to the file holding the directive. Both run as a
pre-pass, so directives inside the spliced text are still honored. A missing
`<path>`, or an `#embed` inside an embedded file, fails the build.

### Variant Expansion

Drivers can define variants via a `variants.json` file. The preprocessor expands
these into multiple driver directories with substituted values, generating one
.c4z per variant combination. Variants can be listed flat or given as
`dimensions`, in which case the cross-product is expanded.

Substitute a variant value with `__NAME__`, or with `%%NAME%%` in Markdown,
where `__NAME__` would render as bold instead.

In any Lua file, `-- #driver-filenames` emits one `"<name>.c4z",` line per
driver the build packages, variants included, `<name>` being the `<Driver name>`
its `driver.c4zproj` gives in that build, so a list of the repo's drivers never
goes stale. `lib/driver-filenames.lua` holds the repo's list that way, for the
GitHub updater and `lib/update-settings.lua`. `-- #embedded-drivers` emits one
`["<host>.c4z"] = { "<driver>.c4z", ... },` line per host in the
`embedded_drivers` answer, under the same names, for `lib/embedded.lua`.

`readme_driver_slug` may name a generated variant, e.g. `<driver>_<suffix>`.
`make build` takes the README and its images from the build output, where only
the generated variants exist.

### Build Secrets

Values that must not live in the repository, such as a cloud API's OAuth client
secret, are substituted into the build tree at preprocess time. Each one is a
`__NAME__` placeholder in source (`%%NAME%%` in Markdown), the same syntax as a
variant value:

```lua
API_CLIENT_SECRET = "__EXAMPLE_CLIENT_SECRET__"
```

`.env.default`, committed at the repository root, declares every name, one
`NAME=` line each, with a comment saying what it is and where to get it. A repo
without it has no build secrets. `tools/preprocess.py` reads only the declared
names, and takes each value from, in order:

1. the process environment
1. `.env`, gitignored: for a local build, `cp .env.default .env` and fill it in
1. on macOS, the login Keychain: a generic password with the service
   `control4-driver-build` and the name as its account, so no file holds it

To put one in the Keychain (`-w` last, with no value, prompts for it and keeps
it out of shell history):

```bash
security add-generic-password -s control4-driver-build -a NAME -w
```

In CI, the Build workflow passes `make build` each build secret by name from the
repository's GitHub Actions secrets (add each name under Settings > Secrets and
variables > Actions), so `make build` and the tools it runs never see any other
secret. The template passes its own: `SUPPORT_CODE_SECRET`, `SUPPORT_PHONE` and
`SUPPORT_EMAIL` with a DriverCentral build, and the four `INFLUXDB_*` with Cloud
Monitoring. A driver's own go in the copier answer `extra_build_secrets`
(`uvx copier update --trust --data extra_build_secrets="NAME OTHER"`), and
`make check` fails when `.env.default` and the workflow disagree. Each value is
a single line.

A name with no value builds as an empty string with a warning, so a pull request
from a fork, which gets no secrets, still builds. A Dependabot pull request gets
none either, whoever pushes to it. A tag build sets `REQUIRE_SECRETS`, and a
missing value fails it when the distribution it builds holds that name's
placeholder, so a release never ships without the secrets its code reads. The
build log says only whether each name was set.

When a build substitutes any placeholder, every driver in it is packaged
encrypted (`encryption="2"` on its `<script>`, set in the build copy of
`driver.xml`), and `make package` deletes the plain-text squished Lua in
`dist/<build>/source`, so neither the `.c4z` nor a CI artifact carries the value
in the clear. Only `build/` keeps it, and that is gitignored and never uploaded.
Keep placeholders out of documentation, since a PDF is not encrypted. The two
exceptions are the support contacts a DriverCentral build's docs give, which are
meant to be read: the secret only keeps them out of the repository. Write the
phone number as `[%%SUPPORT_PHONE%%](tel:__SUPPORT_PHONE__)` and the email
address as `[%%SUPPORT_EMAIL%%](mailto:__SUPPORT_EMAIL__)`, each inside
`#ifdef DRIVERCENTRAL`. The link takes the `__NAME__` form, since mdformat
escapes a `%` in a link. Set `SUPPORT_PHONE` with dashes, `+1-NNN-NNN-NNNN`, so
it also makes the `tel:` link. Only the docs and their PDFs give the contacts.
The README comes from the OSS docs, which never show them, and the listing
description, `resources/drivercentral/description.md`, gives neither.

A DriverCentral build is packaged encrypted with or without a secret.
`make package` then opens every package of an encrypted build and fails unless
each holds `driver.lua.encrypted`, no `driver.lua`, and a `driver.xml` that asks
for encryption.

### The License Gate

`lib/drivercentral.lua` is a DriverCentral build's link to DriverCentral: the
product it sells as, the cloud client that licenses it, and the gate that stops
the driver while it has no license. The client keeps the license in `DC_X`: 1
when licensed (a showroom license too), minus the hours left in a trial, and 0
without one. It is 0 from the driver's late init until the DriverCentral Cloud
driver first answers, and it turns 0 when the Cloud driver stops answering for a
minute.

The gate reads `DC_X` every 10 s and stops the driver after five minutes of 0,
longer than a Cloud driver update or a slow boot, and starts it again as soon as
a license is back. With `dc_pid` 0 the client never starts and the gate stops
the driver at its load, so a build made before its product exists does not run.

Each driver of a DriverCentral build starts the client first in `OnDriverInit`
and the gate at the end of `OnDriverLateInit`:

```lua
--#ifdef DRIVERCENTRAL
local drivercentral = require("lib.drivercentral")
local diagnostics = require("lib.diagnostics")
--#endif

function OnDriverInit()
  --#ifdef DRIVERCENTRAL
  drivercentral:startClient()
  --#else
  C4:AllowExecute(true)
  --#endif
end

function OnDriverLateInit()
  --#ifdef DRIVERCENTRAL
  drivercentral:startGate(diagnostics:wrap(function(licensed)
    -- Stop or start the connection, and show why in Driver Status.
  end, "LicenseGate"))
  --#endif
end
```

The cloud client runs that function when a license comes back, and reports no
error in it, so it goes through `diagnostics:wrap` (see
[Cloud Monitoring](#cloud-monitoring)).

A driver that talks to a device or a cloud checks `drivercentral:licensed()` at
the one place every command passes on its way out, and shows
`drivercentral.UNLICENSED_STATUS` in Driver Status while it is stopped. An OSS
build has no gate, so those calls sit inside `#ifdef DRIVERCENTRAL` too. A
companion that reaches its device only through another driver needs no gate of
its own. Never gate `ExecuteCommand` ahead of the client: the license arrives
through it.

`test/dc_cloud.lua` is a fake Cloud driver that answers the real client, for
testing a driver's gate; `test/test_drivercentral.lua` shows how.

### The Support Code

A DriverCentral build calls `C4:AllowExecute(false)`, which closes Composer's
Lua window to anything typed into it. The Support Code opens it again for an
hour, for support on a system the build runs on. The code changes every UTC day,
and `make support-code` prints the day's code. Entering it again closes the
window early, and so does reloading the driver; a code from yesterday is taken
until 01:00 UTC.

The code is an HMAC of the date under the build secret `SUPPORT_CODE_SECRET`,
which `lib/support-code.lua` takes inside an `#ifdef DRIVERCENTRAL`, so an OSS
build never carries it. Declare it in `.env.default`, give it to CI as an
Actions secret, and keep it in the Keychain for local builds and
`make support-code`. Make it with `openssl rand -hex 32`: it goes into a Lua
string as it is. A secret shorter than 32 characters, or none, turns the code
off: such a build takes no code at all. A tag build fails without it, as for any
build secret.

Each driver of a DriverCentral build takes the code through a property at the
end of its Driver Settings:

```xml
<!-- #ifdef DRIVERCENTRAL -->
<property>
  <name>Support Code</name>
  <type>STRING</type>
  <default/>
  <description>Enter only a code from Finite Labs support. It opens the Lua window for an hour.</description>
  <password>true</password>
</property>
<!-- #endif -->
```

Its `driver.lua` takes the library next to its other requires:

```lua
--#ifdef DRIVERCENTRAL
local supportCode = require("lib.support-code")
--#endif
```

and the property's handler with its other property handlers:

```lua
--#ifdef DRIVERCENTRAL
--- Not logged: the value is the code.
function OPC.Support_Code(propertyValue)
  supportCode:enter(propertyValue)
end
--#endif
```

The library clears the property at once, keeps its value out of the dispatcher's
Trace output, and prints its answer to the Lua output whatever Log Mode is.
While the window is open, Log Level also offers Trace and Ultra (see
[Log Level](#log-level)). A web tab's properties card follows the window by
itself, once the driver calls `lib.ui.tab-properties`' `serve()`. A driver that
shows more elsewhere while the window is open passes
`supportCode:onChange(function(open) ... end)`.

### Log Level

Every driver has the same Log Level property. An OSS build offers `0 - Fatal` to
`6 - Ultra`; a DriverCentral build stops at `4 - Debug`, and offers `5 - Trace`
and `6 - Ultra` only while the Support Code has the Lua window open, since they
show nothing the open window doesn't. The property is a `DYNAMIC_LIST` with no
items, the same in both builds, and the logger fills its list:

```xml
<property>
  <name>Log Level</name>
  <type>DYNAMIC_LIST</type>
  <default>3 - Info</default>
</property>
```

It can't be a `LIST`: Composer takes no `LIST` value that `driver.xml` doesn't
list, so a level added at runtime would show and not stick. Its handler hands
the value to the logger:

```lua
function OPC.Log_Level(propertyValue)
  log:trace("OPC.Log_Level('%s')", propertyValue)
  log:setLogLevel(propertyValue)
end
```

`log:setLogLevel` never goes above what the build allows, puts the property back
to `4 - Debug` when it shows more, and sends the property its list. At Ultra
with Print on it also turns on drivers-common-public's own dumps (`DEBUGPRINT`,
`DEBUG_TIMER`, `DEBUG_RFN`, `DEBUG_URL`, `DEBUG_WEBSOCKET`), which print whole
HTTP requests and websocket frames, logins included, and turns them off
otherwise. Nothing else sets them. The Support Code calls
`log:allowTraceAndUltra(allowed)` as the window opens and closes, which widens
and narrows the list. A page that sets Log Level offers
`log:getLogLevelNames()`.

Below Ultra, a log line of ours masks credentials through `redact.forLog`, as
`lib.http`'s request line does. At Ultra it prints them as they are, as the
dumps do. Anything that leaves the controller, a Cloud Monitoring report among
them, masks through `redact.value` at every level. The Support Code and what
`SendSecretToDevice` and `SendSecretToProxy` send stay out of the log at every
level.

### Cloud Monitoring

`lib/diagnostics.lua` sends Finite Labs an hourly report of each driver
instance's memory use and largest tables, and a report of each error it hits, to
InfluxDB. Its header and LuaDoc say what a report holds and what is scrubbed
from an error before it is sent.

A driver's action can send a report a person asks for with `sendReport`, as a
`device_report` in the logs database. It goes whether Cloud Monitoring is
enabled or not, since the press is the request, and an OSS build prints it in
the Lua output instead.

It takes four build secrets inside an `#ifdef DRIVERCENTRAL`, so an OSS build
carries none and never reports:

- `INFLUXDB_URL`: the server's origin, with no trailing slash
- `INFLUXDB_TOKEN`: a token that can only write, and only to the two databases
- `INFLUXDB_METRICS_DB`: the database the reports go to
- `INFLUXDB_LOGS_DB`: the database the errors go to

Declare them in `.env.default`, give them to CI as Actions secrets, and keep
them in the Keychain for local builds. A build missing any of them never
reports, and a tag build fails without them.

Each driver of a DriverCentral build takes a property, the library and two
handlers, each inside the `#ifdef DRIVERCENTRAL` block the Support Code already
has, right after the Support Code's part, rather than in a block of its own: the
property after the Support Code property, the require after
`lib.support-code`'s, and the handlers after `OPC.Support_Code`.

```xml
<property>
  <name>Cloud Monitoring</name>
  <type>LIST</type>
  <default>Enabled</default>
  <items>
    <item>Disabled</item>
    <item>Enabled</item>
  </items>
  <description>Sends memory and error reports to Finite Labs.</description>
</property>
```

The action goes in `<actions>`, in an `#ifdef DRIVERCENTRAL` of its own unless
the actions already end in one:

```xml
<!-- #ifdef DRIVERCENTRAL -->
<action>
  <name>Diagnostics Snapshot</name>
  <command>DiagnosticsSnapshot</command>
</action>
<!-- #endif -->
```

```lua
local diagnostics = require("lib.diagnostics")
```

```lua
function OPC.Cloud_Monitoring(propertyValue)
  diagnostics:setEnabled(propertyValue == "Enabled")
end

function EC.DiagnosticsSnapshot()
  diagnostics:dumpSnapshot()
end
```

Each driver's `OnDriverLateInit` goes through `diagnostics:wrapLateInit`, right
after the function, in an `#ifdef DRIVERCENTRAL` of its own unless one is next
to it. It turns Cloud Monitoring on from the property before the late init runs,
so an error anywhere in the late init is reported, and `make test` fails a
driver without it:

```lua
--#ifdef DRIVERCENTRAL
OnDriverLateInit = diagnostics:wrapLateInit(OnDriverLateInit)
--#endif
```

A test runs the late init with `ShimLateInit()`, not `OnDriverLateInit()`: the
wrap only reports an error, and `ShimLateInit()` fails the test on it.

A driver's Reset Driver sets Cloud Monitoring back to Enabled, as a fresh
install has it, with its other reset values and in an `#ifdef DRIVERCENTRAL` of
its own unless one is next to it. The `true` runs `OPC.Cloud_Monitoring`, so
reporting turns back on:

```lua
--#ifdef DRIVERCENTRAL
UpdateProperty("Cloud Monitoring", "Enabled", true)
--#endif
```

While enabled, the library wraps the `ON_HANDLER_ERROR`, `ON_TIMER_ERROR` and
`ON_UNHANDLED_REJECTION` that lib.logging sets, and puts them back when
disabled, so a driver sets none of them. A callback no dispatcher runs, such as
`OnZigbeePacketIn`, a TCP client's callbacks or a raw `C4:SetTimer` callback,
goes through `diagnostics:wrap(fn, source)`. A `pcall` that catches an error
itself reports it with `diagnostics:captureError(tostring(err), nil, source)`.

A driver adds its own points to each report with `diagnostics:onReport`:

```lua
diagnostics:onReport(function()
  return {
    { measurement = "example_device", tags = { model = model }, fields = { online = online } },
  }
end)
```

Say in the driver's documentation what its points hold, and never send a name,
an address or a credential.

Each driver's documentation gets a Cloud Monitoring entry right after the
Support Code entry, inside its `#ifdef`. Copy it from a driver that has one,
such as `drivers/tplink_light/www/documentation/index.md` in
[control4-tplink](https://github.com/finitelabs/control4-tplink).
