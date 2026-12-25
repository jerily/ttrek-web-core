# ttrek-web-core

Tcl packages describe their HTTP routes in an installed `app.json`. The shared reader resolves those declarations into native tpathexp routes. The public schema describes both installed packages and application route compositions. [ttrek-web-app/1 schema](api/app-v1.json)

## Support IDs

`package require ttrek-web-core::support-ids` loads the trusted allocator. Call `::ttrek::web::support_ids::initdb $db` to create its private sequence table. The host can then call `::ttrek::web::support_ids::allocate $db $appScope {} real_estate_properties -prefix P -short` in the same transaction that creates the property. Use a stable application scope across requests. For PostgreSQL, supply the storage schema to both procedures when the connection serves more than one schema.

Safe handlers receive the narrower `support_id type ?-prefix text? ?-short?` command. The host supplies the database and app scope. The returned reference is intended for people to read aloud. A separate `public_id` supplies the prefixed KSUID used in links.

## Package discovery

Install the manifest alongside the package index. Give the metadata package the same version as its parent and require that exact metadata version from the parent. Add a metadata entry to that index so a host can find the manifest and assets before loading a handler or opening a database.

```tcl
package ifneeded ttrek-web-forum::manifest 2.0.1 [list apply {{dir} {
    package require ttrek-web-core 0.3.4
    ::ttrek::web::core::register ttrek-web-forum $dir
    package provide ttrek-web-forum::manifest 2.0.1
}} $dir]
```

`::ttrek::web::core::directory package` returns the registered package directory. Use `[file join [::ttrek::web::core::directory ttrek-web-core] api app-v1.json]` to locate the installed schema. `::ttrek::web::core::manifest package` reads and caches its validated package manifest in the interpreter. Pass that value to the route planner. Configuration and bound handlers belong to each individual mount.

A composition can attach a `settings` object to a named entry in `mounts`. Call `::ttrek::web::core::mount_settings $package $node` with its typed tjson object to decode the supplied settings. The procedure accepts the package's declared `settings.*` inputs, checks the JSON types and integer bounds, and returns the supplied values in a Tcl dictionary. Use `::ttrek::web::core::mount_ini_settings $package $values` to decode INI overrides against the same declarations. In composed apps the INI section is `[mount@id]`, where `id` is the mount’s explicit, app-wide unique ID. Merge only its supplied values over that mount’s manifest settings. Unnamed mounts use package defaults. The package applies defaults and validates combinations when it mounts.

## Native mount contract

A trusted package declares `mount.native` as true and `mount.command` as a fully qualified procedure with arguments `router context`. It returns a dictionary with a `service` entry. The host can also consume `connection`, `templates`, `member`, `release`, and request callbacks. Use `::ttrek::web::core::mount_options $context` to apply the composition prefix to the supplied options.

Keep public settings in `options -config` and private inputs in `options -secret_config`. Only a native package can declare private input names in its installed `app.json`. For example, a package that always needs an API key can declare these fields inside `mount`.

```json
{
  "native": true,
  "secretInputs": {
    "api_key": {"required": true},
    "webhook_secret": {"required": false}
  }
}
```

`::ttrek::web::core::mount_secrets $package $options` validates the dictionary and returns the declared fields. Omitted optional fields have the empty value. The manifest contains names and boolean requirements only. A private name cannot also be a `settings.*` or `policy.*` input. Without a declaration the only accepted private dictionary is empty.

Check conditional requirements in the package. Initialize the client or key handles, remove `-secret_config` before binding routes, and return the prepared service with its cleanup command. Never pass the original options to a renderer, widget, handler or logger.

Declare companion package names in `mount.requires` and enable named instances with `mount.instances`. The host resolves companions before consumers. Packages supplying application handler routes declare `mount.handlerRoutes` instead of `mount.native`.

An installed package can require a companion to enable at least one boolean input. For example, Team declares these fields inside `mount`.

```json
{
  "requires": ["ttrek-web-user"],
  "requiresInputs": {
    "ttrek-web-user": {
      "anyTrue": ["policy.collect_names", "policy.collect_display_name"]
    }
  }
}
```

Each key in `mount.requiresInputs` must name a direct companion in `mount.requires` and resolve to exactly one mounted provider. Each `anyTrue` list contains distinct, declared boolean `settings.*` or `policy.*` inputs. Every list must have at least one true value. An invalid declaration or unmet requirement stops composition.

After merging public settings and INI overrides, call `::ttrek::web::core::validate_mount_inputs $mountSettings $policies`. Both dictionaries use provider keys such as `ttrek-web-files@uploads`. Include every mount in `mountSettings`, even when its settings are empty. In `policies`, supply the configured policy values by provider. Omitted inputs use their declared defaults. Pass the result through `app manifest inputRequirements` in the native mount context. It contains each provider's groups of required input names and excludes their values.

Use `mount.hooks` for lifecycle and policy procedures. For each hook, `mount.bindings` can list platform commands that the host passes as leading arguments. Both declarations belong to the installed package. Project settings cannot supply command names.

## Browser bundles

An application or mounted package declares the catalog bundles its pages can use with `"assetBundles": ["markdown-editor"]` in `app.json`. A host calls `::ttrek::web::core::bundle_selection $document $packages` with the typed composition manifest and mounted package names to collect and validate those declarations.

A native package calls `::ttrek::web::core::install_component_routes $router` during mounting. On pages that need the editor, call `set fields [::ttrek::web::core::page_bundle $fields markdown-editor]` after applying the layout context. Include `{% include "page-assets.jinja" %}` once in the master's head to render the selected styles and module. Multiple mounts share the same content-hashed URLs.

## Content editors

An installed package may declare `mount.editor` to connect its writing forms to a direct child file library. `fileInputs` lists the declared boolean settings that require that library when explicitly enabled. Editors declare `settings.master_template` as a string that selects the project master. `templates` names a no-argument procedure returning the package’s built-in Jinja templates. The host can validate a selected layout before mounting the package. Standalone file libraries can use any available prefix.

## Widget exports

An installed manifest may export widgets in a `widgets` object with a public
`namespace` and an `elements` map. The shared reader validates each element's
template path, provider command prefixes, property types and access rule.
`ttrek-web-widgets` discovers these exports from the host's mounted packages.
The same `signedIn` and `permission` rules apply to routes and widgets. [Manifest schema](api/app-v1.json)

## Install routes

In `app.json`, map each method in a route’s `operations` object to a JSON file directly under `api/`, such as `"operations": {"POST": "api/save.json"}`. Package routes can select a single operation in a shared file with a JSON pointer such as `api/operations.json#/save`.

```tcl
package require ttrek-web-core 0.3.4
set manifest [::ttrek::web::core::manifest ttrek-web-forum]
set plan [::ttrek::web::core::route_plan $manifest /discuss $config]
::ttrek::web::core::install $router $plan
```

The caller supplies an existing router and a prepared package configuration. The optional arguments to `route_plan` are the settings dictionary, policy dictionary, and command adapter, in that order. Use `when.anyTrue` for Boolean inputs or `"when": {"contains": {"input": "settings.enabled_flows", "value": "google"}}` for exact membership in a comma-separated string. Whitespace around each member is ignored. The package handler or hosting application enforces request-time access. The returned dictionary contains all candidate `paths` for collision checks, ordered router `middleware`, and enabled `routes`. A route carries `id`, `methods`, `path`, `handler`, and native router `options`. A root mount registers identical bare and trailing-slash index aliases once.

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

## Manifest placements

A mounted package can publish a named links point with `"extensionPoints":{"user/account_actions.links":"links"}`. Package and app manifests contribute a route or widget with `placements`. For example, `{"route":"staff","into":["user/account_actions.links"],"labelKey":"market:staff"}` selects the declaring app’s or package’s local GET route. `{"mount":"members","id":"account"}` selects a route by another mount’s unique ID. Routes use their declared URL and access rule.

Compile the plan once per revision with `placement_plan $typedApp $mounts $settings $appRoot`. A widget calls `placement_links $point $request $context $authorize` to get typed, ordered, localized links. The callback receives the live access rule, request and context. Console detail pages check both the console entry grant and widget access. A placement gives a source visibility in that destination. Authorization at the destination still applies.

## Registered browser files

List the package's public styles, scripts, fonts and images explicitly in `app.json`. An application uses `public/` paths. An installed package uses `assets/` paths. Keep the names of related files relative in CSS and module imports.

```json
{"cdn":{"files":["assets/menu.css","assets/menu.js"]}}
```

The host binds a `ttrek-web-cdn` context to each request. Pass typed template fields through `::ttrek::web::core::browser_fields` immediately before rendering. Keep this data out of persisted template caches. A native template can write `{{ ttrek_cdn['ttrek-web-user/assets/account.css'] or assets ~ '/account.css' }}`. A standalone request keeps its original local path. Continue declaring component dependencies in `assetBundles`.
