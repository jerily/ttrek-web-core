# ttrek-web-core

Tcl packages describe their HTTP routes in an installed `app.json`. The shared reader resolves those declarations into native tpathexp routes. The public schema describes both installed packages and application route compositions. [ttrek-web-app/1 schema](schemas/app-v1.json)

## Package discovery

Install the manifest alongside the package index. Give the metadata package the same version as its parent and require that exact metadata version from the parent. Add a metadata entry to that index so a host can find the manifest and assets before loading a handler or opening a database.

```tcl
package ifneeded ttrek-web-forum::manifest 1.0.0 [list apply {{dir} {
    package require ttrek-web-core 0.2.10
    ::ttrek::web::core::register ttrek-web-forum $dir
    package provide ttrek-web-forum::manifest 1.0.0
}} $dir]
```

`::ttrek::web::core::directory package` returns the registered package directory. Use `[file join [::ttrek::web::core::directory ttrek-web-core] schemas app-v1.json]` to locate the installed schema. `::ttrek::web::core::manifest package` reads and caches its validated package manifest in the interpreter. Pass that value to the route planner. Configuration and bound handlers belong to each individual mount.

A composition can attach a `settings` object to a named entry in `mounts`. Call `::ttrek::web::core::mount_settings $package $node` with its typed tjson object to decode the supplied settings. The procedure accepts the package's declared `settings.*` inputs, checks the JSON types and integer bounds, and returns the supplied values in a Tcl dictionary. Use `::ttrek::web::core::mount_ini_settings $package $values` to decode INI overrides against the same declarations. In composed apps the INI section is `[mount@id]`, where `id` is the mount’s explicit, app-wide unique ID. Merge only its supplied values over that mount’s manifest settings. Unnamed mounts use package defaults. The package applies defaults and validates combinations when it mounts.

## Content editors

An installed package may declare `mount.editor` to connect its writing forms to a direct child file library. `fileInputs` lists the declared boolean settings that require that library when explicitly enabled. `layoutInput` names the declared string setting for a project master template. `templates` names a no-argument procedure returning the package’s built-in Jinja templates. The host can validate a selected layout before mounting the package. Standalone file libraries can use any available prefix.

## Widget exports

An installed manifest may export widgets in a `widgets` object with a public
`namespace` and an `elements` map. The shared reader validates each element's
template path, provider command prefixes, property types and access rule.
`ttrek-web-widgets` discovers these exports from the host's mounted packages.
The same `signedIn` and `permission` rules apply to routes and widgets. [Manifest schema](schemas/app-v1.json)

## Install routes

```tcl
package require ttrek-web-core 0.2.10
set manifest [::ttrek::web::core::manifest ttrek-web-forum]
set plan [::ttrek::web::core::route_plan $manifest /discuss $config]
::ttrek::web::core::install $router $plan
```

The caller supplies an existing router and a prepared package configuration. The optional arguments to `route_plan` are the settings dictionary, policy dictionary, and command adapter, in that order. Boolean inputs in `when.anyTrue` select routes at mount time. The package handler or hosting application enforces request-time access. The returned dictionary contains all candidate `paths` for collision checks, ordered router `middleware`, and enabled `routes`. A route carries `id`, `methods`, `path`, `handler`, and native router `options`. A root mount registers identical bare and trailing-slash index aliases once.

Each command prefix begins with a fully qualified Tcl procedure. A string argument is literal. The object `{"bind":"config"}` inserts the supplied configuration as one Tcl argument. The prefix `["::ttrek::web::blog::dispatch", {"bind":"config"}, "view"]` becomes `[list ::ttrek::web::blog::dispatch $config view]`. At dispatch, the router appends the request, context, and path parameters. Enter hooks receive context and request. Leave hooks receive context, request, and response.

A host that initializes a mount lazily can supply a command adapter. The planner calls `{*}$adapter $command $indexes` for each enabled handler and hook. The adapter returns a Tcl command prefix. The zero-based indexes identify bound arguments even when a literal argument has the same value. `install router plan ?handlerWrapper?` optionally wraps handlers as `[list {*}$handlerWrapper $handler]`, preserving each original prefix as one argument.

`::ttrek::web::core::options defaults ?key value ...?` merges explicit named options into a defaults dictionary. Unknown keys and unpaired values raise an error.

## HTTP and resource helpers

These commands are available in `::ttrek::web::core` starting with 0.2.3.

| Command | Result |
| --- | --- |
| `header request name` | Looks up a header case-insensitively and returns an empty string if absent. |
| `response status body ?type?` | Builds a response with cache and browser security headers. The default content type is UTF-8 HTML. |
| `form request ?maximum?` | Parses a URL-encoded request body into a dictionary and rejects duplicate field names. The limit defaults to 32768 characters and applies before optional base64 decoding. |
| `decode value` | Decodes a single form component, including plus signs and percent-encoded UTF-8. |
| `read_text filename` | Reads a UTF-8 text resource. |
| `read_operations filename overrides` | Returns a dictionary mapping operation names to JSON strings. Pass an empty dictionary for the original definitions or map JSON paths to dictionaries of numeric limits. |

Form and decoding errors carry the Tcl error code `{WEB CORE status}`.

## Build and test

Install tjson 1.0.30 and tpathexp 1.2.0 for the same Tcl ABI as the runtime. Configure with CMake and run CTest before installing.

```sh
cmake -S . -B build
ctest --test-dir build --output-on-failure
cmake --install build --prefix /path/to/prefix
```

## Request-bound CSRF adapter

Hosts can bind `csrf` to `[list ::ttrek::web::core::safe_interp_csrf $provider $request $context]` in a safe interpreter. The child calls `csrf issue` or `csrf verify $token`. The provider receives `operation request context submitted`. An account host supplies `[list ::ttrek::web::user::csrf $auth]`, which owns session lookup, origin checks and MAC verification.

## Safe JSON conversions

Hosts can alias `json` to `::ttrek::web::core::safe_interp_json` starting in 0.2.5. The child can call `json json_to_simple $text`, `json json_to_typed $text` or `json typed_to_json $node`. Parsing and serialization enforce a 1 MiB UTF-8 document limit and a nesting limit of 32.

## Safe interpreter commands

Application packages declare one public command and a fully qualified Tcl target at the top level of `app.json`. The last component of the target name starts with `safe_interp_`. The optional binding is `mount` (the default) or `instances`. A background service such as patch declares the same object and receives its grant from the host.

```json
"safeInterp": {
  "command": "email",
  "target": "::ttrek::web::mail::safe_interp_email",
  "binding": "instances"
}
```

Publish the target through the package’s `::handler` Tcl package. For instance bindings, a companion named `<target>_sample` supplies a disposable preview service.
