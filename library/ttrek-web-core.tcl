package require Tcl
package require ttrek-web-cdn 0.1.0
package require tjson 1.0.30
package require tpathexp

namespace eval ::ttrek::web::core {
    variable directories [dict create]
    variable manifests [dict create]
    variable methods {GET HEAD POST PUT DELETE OPTIONS PATCH TRACE CONNECT}
}
source [file join [file dirname [info script]] widgets.tcl]
source [file join [file dirname [info script]] placements.tcl]
source [file join [file dirname [info script]] http.tcl]
source [file join [file dirname [info script]] components.tcl]
source [file join [file dirname [info script]] json.tcl]

# Merge named options into their declared defaults.
proc ::ttrek::web::core::options {defaults args} {
    if {[llength $args] % 2} {error "options must be name/value pairs"}
    foreach {key value} $args {
        if {![dict exists $defaults $key]} {error "unknown option: $key"}
        dict set defaults $key $value
    }
    return $defaults
}

# The router prefix belongs to the composition, never to a private binding.
proc ::ttrek::web::core::mount_options {context {prefixPath -prefix}} {
    set options [dict getdef $context options {}]
    if {[dict exists $context secret_config] || [dict exists $context -secret_config]} {
        error "Use options -secret_config for private mount inputs"
    }
    # An empty dictionary is equivalent to omission, even for command-only
    # packages with no configuration. Never echo malformed credential input.
    foreach key {-config -secret_config} {
        if {[catch {dict size [dict getdef $options $key {}]} size]} {
            error "$key must be a dictionary"
        }
        if {!$size} {dict unset options $key}
    }
    check_public_config [dict getdef $options -config {}] {}
    if {[dict exists $context prefix]} {
        dict set options {*}$prefixPath [dict get $context prefix]
    }
    return $options
}

proc ::ttrek::web::core::check_public_config {config privateNames} {
    if {[catch {dict size $config}]} {error "-config must be a dictionary"}
    foreach key [list secret_config -secret_config {*}$privateNames] {
        if {[dict exists $config $key] || [dict exists $config properties $key]} {
            error "Private mount inputs belong in -secret_config"
        }
    }
}

# The installed manifest describes names only. Values belong to this call
# and must never be merged into settings or cached in the manifest.
proc ::ttrek::web::core::mount_secrets {package options} {
    set inputs [dict getdef [manifest $package] mount secretInputs {}]
    set secrets [dict getdef $options -secret_config {}]
    if {[catch {dict size $secrets}]} {error "-secret_config must be a dictionary"}
    foreach name [dict keys $secrets] {
        if {![dict exists $inputs $name]} {error "Undeclared secret input for $package"}
    }
    check_public_config [dict getdef $options -config {}] [dict keys $inputs]
    dict for {name field} $inputs {
        if {![dict exists $secrets $name]} {dict set secrets $name {}}
        if {[dict get $field required] && [string trim [dict get $secrets $name]] eq {}} {
            error "$package requires -secret_config $name"
        }
    }
    return $secrets
}

# Resolve dependencies in declaration order, retaining distinct mount IDs.
proc ::ttrek::web::core::mount_order {catalog packages {requested {}}} {
    set ordered {}
    if {$requested eq {}} {set requested $packages}
    foreach package $requested {
        if {$package ni $packages} {error "Undeclared package mount $package"}
        visit_mount $catalog $packages $package {} ordered
    }
    return [dict keys $ordered]
}

# Order a mounted instance after all its package dependencies.
proc ::ttrek::web::core::visit_mount {catalog packages package ancestors result} {
    upvar 1 $result ordered
    if {[dict exists $ordered $package]} {return}
    if {$package in $ancestors} {error "Circular mount dependency: [join [list {*}$ancestors $package] { -> }]"}
    set name [lindex [split $package @] 0]
    if {![dict exists $catalog $name]} {error "Unknown trusted mount $package"}
    lappend ancestors $package
    foreach required [dict getdef $catalog $name requires {}] {
        if {$required ni $packages} {error "$package requires a $required mount"}
        visit_mount $catalog $packages $required $ancestors ordered
    }
    dict set ordered $package 1
}

# Register an installed package's asset and manifest directory.
proc ::ttrek::web::core::register {package directory} {
    variable directories
    variable manifests
    dict set directories $package [file normalize $directory]
    dict unset manifests $package
}

# Locate package metadata without loading its handlers or stores.
proc ::ttrek::web::core::directory {package} {
    variable directories
    if {![dict exists $directories $package]} {
        package require ${package}::manifest
    }
    return [dict get $directories $package]
}

# Check an object's required and optional fields with their JSON types.
proc ::ttrek::web::core::fields {node required {optional {}}} {
    lassign $node type object
    if {$type ne "M"} {error "expected a manifest object"}
    foreach name [dict keys $required] {
        if {![dict exists $object $name]} {error "missing manifest field: $name"}
    }
    set allowed [dict merge $required $optional]
    dict for {name field} $object {
        if {![dict exists $allowed $name] || [lindex $field 0] ne [dict get $allowed $name]} {
            error "invalid manifest field: $name"
        }
    }
    return $object
}

# Read an array of distinct JSON strings.
proc ::ttrek::web::core::strings {node} {
    set result {}
    foreach entry [lindex $node 1] {
        lassign $entry type value
        if {$type ne "S" || $value in $result} {error "expected distinct strings"}
        lappend result $value
    }
    if {![llength $result]} {error "expected a nonempty list"}
    return $result
}

# Decode command words and record the exact positions of configuration bindings.
proc ::ttrek::web::core::command {node} {
    set entries [lindex $node 1]
    lassign [lindex $entries 0] type name
    if {$type ne "S" || ![regexp {^(::[a-zA-Z_][a-zA-Z0-9_-]*)+$} $name]} {
        error "expected a fully qualified Tcl procedure"
    }
    set words [list $name]
    set bindings {}
    foreach entry [lrange $entries 1 end] {
        lassign $entry type value
        switch -- $type {
            S {lappend words $value}
            M {
                if {[dict size $value] != 1 || ![dict exists $value bind] || [dict get $value bind] ne {S config}} {
                    error "expected a config binding"
                }
                lappend bindings [llength $words]
                lappend words {}
            }
            default {error "expected a literal command word or a config binding"}
        }
    }
    return [list $words $bindings]
}

# Compile the optional enter and leave prefixes of one layer.
proc ::ttrek::web::core::hooks {fields} {
    set result {}
    foreach hook {enter_proc leave_proc} {
        if {[dict exists $fields $hook]} {dict set result -$hook [command [dict get $fields $hook]]}
    }
    return $result
}

# Read package metadata and validate each route once per interpreter.
proc ::ttrek::web::core::manifest {package} {
    variable manifests
    if {[dict exists $manifests $package]} {return [dict get $manifests $package]}
    set file [file join [directory $package] app.json]
    set channel [open $file r]
    try {
        fconfigure $channel -encoding utf-8 -translation lf
        set source [read $channel 1048577]
    } finally {close $channel}
    if {[string length [encoding convertto utf-8 $source]] > 1048576} {error "Oversized package manifest"}
    set tree [::tjson::json_to_typed_strict $source 32]
    set result [parse $package $tree]
    dict set manifests $package $result
    return $result
}

# Validate documented public commands and host-supplied callbacks.
proc ::ttrek::web::core::validate_docs {kind node} {
    dict for {name declaration} [lindex $node 1] {
        if {$kind eq "commands"} {command [list L [list [list S $name]]]}
        set spec [fields $declaration {arguments L returns S summary S}]
        foreach key {returns summary} {
            if {[lindex [dict get $spec $key] 1] eq {}} {error "expected $key in documentation for $name"}
        }
        foreach argument [lindex [dict get $spec arguments] 1] {
            if {[lindex $argument 0] ne "S" || [lindex $argument 1] eq {}} {
                error "expected an argument name in documentation for $name"
            }
        }
    }
}

# Check the public child alias and the fully qualified host implementation.
proc ::ttrek::web::core::validate_safe_interp {package spec} {
    if {![dict exists $spec safeInterp]} {
        if {[string match ttrek-web-* $package] && $package ni {ttrek-web-core ttrek-web-adapters ttrek-web-widgets ttrek-web-host ttrek-web-components ttrek-web-admin-console ttrek-web-reqmon ttrek-web-ratelimit}} {
            error "$package requires a safeInterp declaration"
        }
        return
    }
    set fields [fields [dict get $spec safeInterp] {command S target S} {binding S}]
    if {![regexp {^[A-Za-z_][A-Za-z0-9_-]*$} [lindex [dict get $fields command] 1]]} {
        error "safeInterp.command must be a simple Tcl command name"
    }
    set target [dict get $fields target]
    command [list L [list $target]]
    if {![regexp {^safe_interp_[A-Za-z0-9_-]+$} [namespace tail [lindex $target 1]]]} {
        error "safeInterp.target must name a safe_interp_ procedure"
    }
    if {[dict exists $fields binding] && [lindex [dict get $fields binding] 1] ni {mount instances}} {
        error "Invalid safe interpreter binding convention"
    }
}

proc ::ttrek::web::core::input_name {name} {
    expr {$name ni {settings.secret_config policy.secret_config} &&
          [regexp {^(settings|policy)\.[A-Za-z_][A-Za-z_0-9]*$} $name]}
}

# Validate package mount settings and normalize the manifest for planning.
proc ::ttrek::web::core::parse {package tree} {
    set common {format S package S summary S routes L routerMiddleware L}
    set optional {commands M callbacks M $schema S safeInterp M}
    set background [expr {[lindex $tree 0] eq "M" && [dict exists [lindex $tree 1] service]}]
    if {$package eq "ttrek-web-components"} {
        set spec [fields $tree [dict merge $common {commands M}] {$schema S cdn M}]
    } elseif {$package eq "ttrek-web-widgets"} {
        set spec [fields $tree [dict merge $common {cdn M}] {$schema S}]
    } elseif {$background} {
        set spec [fields $tree [dict merge $common {service S}] [dict merge $optional {requires L}]]
    } else {
        set spec [fields $tree [dict merge $common {mount M inputs M router M}] [dict merge $optional {widgets M assetBundles L placements L extensionPoints M cdn M}]]
    }
    set manifest [::tjson::typed_to_simple $tree]
    if {[dict exists $spec cdn]} {
        ::ttrek::web::cdn::declarations [dict get $spec cdn] $package
    }
    if {[dict exists $spec assetBundles]} {
        dict set manifest assetBundles [bundle_names [dict get $spec assetBundles]]
    }
    if {[dict get $manifest format] ne "ttrek-web-app/1" || [dict get $manifest package] ne $package ||
        ![regexp {^[a-zA-Z0-9_-]+(::[a-zA-Z0-9_-]+)*$} $package]} {
        error "expected a ttrek-web-app/1 manifest for $package"
    }
    validate_safe_interp $package $spec
    foreach field {commands callbacks} {
        if {[dict exists $spec $field]} {validate_docs $field [dict get $spec $field]}
    }
    if {$package in {ttrek-web-components ttrek-web-widgets}} {
        if {[dict get $manifest summary] eq {} || [llength [dict get $manifest routes]] || [llength [dict get $manifest routerMiddleware]]} {
            error "Invalid browser provider manifest: $package"
        }
        return $manifest
    }
    if {$background} {
        set mount $spec
    } else {
        set mount [fields [dict get $spec mount] {command S prefix M docs S} {
            editor M requires L requiresInputs M instances BOOL native BOOL handlerRoutes BOOL hooks M bindings M secretInputs M
        }]
    }
    set companions {}
    if {[dict exists $mount requires] && [llength [lindex [dict get $mount requires] 1]]} {
        set companions [strings [dict get $mount requires]]
        foreach dependency $companions {
            if {![regexp {^ttrek-web-[a-z][a-z0-9-]*$} $dependency] || $dependency eq $package} {error "Invalid mount companion: $dependency"}
        }
    }
    if {[dict exists $mount requiresInputs]} {
        set requirements [lindex [dict get $mount requiresInputs] 1]
        if {![dict size $requirements]} {error "Expected a nonempty mount.requiresInputs"}
        dict for {dependency rule} $requirements {
            if {$dependency ni $companions} {error "$dependency must be declared in $package mount.requires"}
            set condition [fields $rule {anyTrue L}]
            foreach name [strings [dict get $condition anyTrue]] {
                if {![input_name $name]} {error "Invalid input for $dependency: $name"}
            }
        }
    }
    if {$background} {
        if {[dict get $manifest service] ne "background" || [dict get $manifest summary] eq {} ||
            [llength [dict get $manifest routes]] || [llength [dict get $manifest routerMiddleware]]} {
            error "Invalid background service manifest for $package"
        }
        return $manifest
    }
    if {[dict getdef $manifest mount native false] && [dict getdef $manifest mount handlerRoutes false]} {
        error "A native mount cannot also supply handler routes"
    }
    if {[dict exists $mount secretInputs]} {
        if {![dict getdef $manifest mount native false]} {error "Only native mounts can declare secret inputs"}
        dict for {name field} [lindex [dict get $mount secretInputs] 1] {
            if {$name eq "secret_config" || ![regexp {^[a-z][a-z0-9_]*$} $name] || [dict exists $manifest inputs settings.$name] ||
                [dict exists $manifest inputs policy.$name]} {
                error "Invalid or public secret input: $name"
            }
            fields $field {required BOOL}
        }
    }
    dict for {name procName} [lindex [dict getdef $mount hooks {M {}}] 1] {
        if {$name ni {init launch provision filePolicy page post handler browserPolicy publicAsset unavailable widgetRender middleware}} {
            error "Unknown mount hook: $name"
        }
        command [list L [list $procName]]
    }
    dict for {name keys} [lindex [dict getdef $mount bindings {M {}}] 1] {
        if {![dict exists $manifest mount hooks $name] || [lindex $keys 0] ne "L"} {
            error "Invalid mount hook bindings: $name"
        }
        foreach key [strings $keys] {
            if {![regexp {^[a-z][a-zA-Z0-9]*$} $key]} {error "Invalid mount binding: $key"}
        }
    }
    command [list L [list [dict get $mount command]]]
    if {[dict get $manifest summary] eq {} || [dict get $manifest mount docs] eq {}} {
        error "expected a package summary and mounting documentation"
    }
    if {[dict exists $spec widgets]} {
        dict set manifest widgets [parse_widgets [dict get $spec widgets]]
    }
    if {[dict exists $spec placements]} {dict set manifest placements [parse_placements [dict get $spec placements]]}
    if {[dict exists $spec extensionPoints]} {
        dict for {name kind} [dict get $manifest extensionPoints] {
            if {![placement_point $name] || $kind ni {links dashboard}} {error "Invalid extension point: $name"}
        }
    }
    fields [dict get $mount prefix] {option S default S allowRoot BOOL} {key S}
    set prefix [dict get $manifest mount prefix]
    if {![regexp {^-[a-zA-Z_][a-zA-Z0-9_-]*$} [dict get $prefix option]]} {error "invalid mount prefix option"}
    if {[dict exists $prefix key] && [dict get $prefix key] eq {}} {error "expected a mount prefix key"}
    set default [dict get $prefix default]
    if {$default ni {{} /} && [string trimright $default /] ne $default} {error "invalid default mount prefix"}
    normalize_prefix $default [dict get $prefix allowRoot]
    fields [dict get $spec router] {engine S strict BOOL}
    if {[dict get $manifest router engine] ne "tpathexp"} {error "unsupported route engine"}
    dict for {flag input} [lindex [dict get $spec inputs] 1] {
        set type [dict get $manifest inputs $flag type]
        switch -- $type {
            boolean {fields $input {type S default BOOL summary S}}
            string {fields $input {type S default S summary S}}
            integer {
                fields $input {type S default N summary S} {minimum N maximum N}
                validate_integer_bounds $flag [dict get $manifest inputs $flag]
            }
            default {error "invalid route input: $flag"}
        }
        if {![input_name $flag] || [dict get $manifest inputs $flag summary] eq {}} {
            error "invalid route input: $flag"
        }
    }
    if {[dict exists $mount editor]} {
        set editor [fields [dict get $mount editor] {fileInputs L templates S}]
        foreach name [strings [dict get $editor fileInputs]] {
            if {![dict exists $manifest inputs settings.$name] || [dict get $manifest inputs settings.$name type] ne "boolean"} {
                error "Editor setting $name must name a declared boolean input"
            }
        }
        if {[dict getdef $manifest inputs settings.master_template type {}] ne "string"} {
            error "Editors must declare a string master_template setting"
        }
        command [list L [list [dict get $editor templates]]]
    }
    set middleware {}
    foreach node [lindex [dict get $spec routerMiddleware] 1] {
        set layer [hooks [fields $node {} {enter_proc L leave_proc L}]]
        if {![dict size $layer]} {error "empty router middleware layer"}
        lappend middleware $layer
    }
    dict set manifest routerMiddleware $middleware
    set routes {}
    set ids {}
    set registered {}
    foreach node [lindex [dict get $spec routes] 1] {
        set route [parse_route $node $manifest]
        set id [dict get $route id]
        set path [dict get $route path]
        if {[dict exists $ids $id]} {error "duplicate route ID: $id"}
        dict set ids $id 1
        foreach method [dict get $route methods] {
            if {[dict exists $registered $path $method] || [dict exists $registered $path ANY] ||
                ($method eq "ANY" && [dict exists $registered $path])} {error "duplicate route: $method $path"}
            dict set registered $path $method 1
        }
        lappend routes $route
    }
    dict set manifest routes $routes
    return $manifest
}

# Check one route's declared methods, path, bindings, and mount conditions.
proc ::ttrek::web::core::parse_route {node manifest} {
    variable methods
    set spec [fields $node {id S summary S methods L path S handler L} \
        {when M enter_proc L leave_proc L access M operations M}]
    set route [::tjson::typed_to_simple $node]
    set id [dict get $route id]
    if {[dict get $route summary] eq {}} {error "expected a summary for route $id"}
    if {![regexp {^[a-z][a-z0-9._-]*$} $id]} {error "invalid route ID: $id"}
    set verbs [strings [dict get $spec methods]]
    foreach verb $verbs {
        if {$verb ni $methods && $verb ne "ANY"} {error "invalid HTTP method: $verb"}
    }
    if {"ANY" in $verbs && [llength $verbs] > 1} {error "ANY must be used alone"}
    set suffix [dict get $route path]
    if {$suffix ne {} && [string index $suffix 0] ne "/"} {error "invalid route path: $suffix"}
    # Check native path syntax before installing any part of a manifest.
    set matcher [::tpathexp::compile -strict [dict get $manifest router strict] -- /mount$suffix]
    $matcher destroy
    if {[dict exists $spec when]} {
        set when [fields [dict get $spec when] {} {anyTrue L contains M}]
        if {[dict size $when] != 1} {error "expected one route condition on $id"}
        if {[dict exists $when anyTrue]} {
            foreach flag [strings [dict get $when anyTrue]] {
                if {[dict getdef $manifest inputs $flag type {}] ne "boolean"} {error "unknown condition on $id: $flag"}
            }
        } else {
            set match [fields [dict get $when contains] {input S value S}]
            set input [lindex [dict get $match input] 1]
            set value [lindex [dict get $match value] 1]
            if {[dict getdef $manifest inputs $input type {}] ne "string" ||
                $value eq {} || [string trim $value] ne $value || [string first , $value] >= 0} {
                error "invalid membership condition on $id"
            }
        }
    }
    if {[dict exists $spec access]} {
        parse_access $id [dict get $spec access]
    }
    if {[dict exists $spec operations]} {
        dict for {method reference} [lindex [dict get $spec operations] 1] {
            lassign $reference type path
            if {$method ni $verbs || $type ne "S" ||
                ![regexp {^api/[A-Za-z0-9_][A-Za-z0-9_-]*\.json(#/.*)?$} $path]} {
                error "invalid operation for $id: $method"
            }
        }
    }
    dict set route handler [command [dict get $spec handler]]
    foreach {hook decoded} [hooks $spec] {dict set route [string range $hook 1 end] $decoded}
    return $route
}

# Bind a mount as a single word and optionally adapt the completed prefix.
proc ::ttrek::web::core::bind {command config adapter} {
    lassign $command words bindings
    foreach index $bindings {lset words $index $config}
    if {[llength $adapter]} {return [{*}$adapter $words $bindings]}
    return $words
}

# Build native hook options from the route or router layer.
proc ::ttrek::web::core::bind_hooks {layer config adapter} {
    set result {}
    dict for {hook command} $layer {dict set result $hook [bind $command $config $adapter]}
    return $result
}

# Decode a composition mount's typed JSON settings against its installed package.
proc ::ttrek::web::core::mount_settings {package node} {
    lassign $node tag entries
    if {$tag ne "M"} {error "$package mount settings must be an object"}
    decode_mount_settings $package $entries json
}

# INI values are literal text. The package declares the type for each key.
proc ::ttrek::web::core::mount_ini_settings {package values} {
    decode_mount_settings $package $values ini
}

proc ::ttrek::web::core::decode_mount_settings {package entries format} {
    set inputs [dict get [manifest $package] inputs]
    set result {}
    dict for {key value} $entries {
        if {![dict exists $inputs settings.$key]} {error "Unknown $package mount setting: $key"}
        set input [dict get $inputs settings.$key]
        set type [dict get $input type]
        if {$format eq "json"} {
            lassign $value tag value
            if {$tag ne [dict get {boolean BOOL integer N string S} $type]} {error "$package setting $key requires a JSON $type"}
        } elseif {$type eq "boolean"} {
            switch -nocase -- $value {
                1 - true - yes - on {set value 1}
                0 - false - no - off {set value 0}
                default {error "$package setting $key requires a boolean"}
            }
        }
        if {$type eq "integer"} {validate_integer_bounds $key [dict replace $input default $value]}
        dict set result $key $value
    }
    return $result
}

# Resolve inputs used by route conditions and validate supplied booleans.
proc ::ttrek::web::core::route_inputs {inputs settings policy {types {boolean string}}} {
    set groups [dict create settings $settings policy $policy]
    set values {}
    dict for {name input} $inputs {
        set type [dict get $input type]
        if {$type ni $types} continue
        lassign [split $name .] group key
        set value [dict get $input default]
        if {[dict exists $groups $group $key]} {set value [dict get $groups $group $key]}
        if {$type eq "boolean" && ![string is boolean -strict $value]} {error "$key must be a boolean"}
        dict set values $name $value
    }
    return $values
}

# Native packages also use the resolved boolean flags to prepare form fields.
proc ::ttrek::web::core::flags {inputs settings policy} {
    route_inputs $inputs $settings $policy boolean
}

proc ::ttrek::web::core::any_true {values names} {
    foreach name $names {
        if {[dict get $values $name]} {return true}
    }
    return false
}

# Check installed companions only after resolving instances and configuration.
# Keep the groups of required names for each provider, never the input values.
proc ::ttrek::web::core::validate_mount_inputs {mountSettings {policies {}}} {
    set providers {}
    foreach provider [dict keys $mountSettings] {
        dict lappend providers [lindex [split $provider @] 0] $provider
    }
    set requirements {}
    foreach package [dict keys $providers] {
        dict for {dependency rule} [dict getdef [manifest $package] mount requiresInputs {}] {
            set matches [dict getdef $providers $dependency {}]
            if {[llength $matches] != 1} {error "$package requires exactly one $dependency mount"}
            set provider [lindex $matches 0]
            set inputs [dict get [manifest $dependency] inputs]
            set names [dict get $rule anyTrue]
            foreach name $names {
                if {[dict getdef $inputs $name type {}] ne "boolean"} {
                    error "$package requires a declared boolean input on $dependency: $name"
                }
            }
            set values [flags $inputs [dict get $mountSettings $provider] [dict getdef $policies $provider {}]]
            if {![any_true $values $names]} {
                error "$package requires $dependency to enable [join $names { or }]"
            }
            dict lappend requirements $provider $names
        }
    }
    return $requirements
}

# Normalize a literal mount prefix for joining relative route paths.
proc ::ttrek::web::core::normalize_prefix {prefix allowRoot} {
    set prefix [string trimright $prefix /]
    if {$prefix eq {} && !$allowRoot} {error "mount prefix must be a non-root local path"}
    if {![regexp {^(/[A-Za-z0-9_-]+)*$} $prefix]} {error "mount prefix must be a literal local path"}
    return $prefix
}

# Resolve enabled routes, reserved paths and middleware for one mount.
proc ::ttrek::web::core::route_plan {manifest prefix config {settings {}} {policy {}} {commandAdapter {}}} {
    set prefix [normalize_prefix $prefix [dict get $manifest mount prefix allowRoot]]
    set inputs [route_inputs [dict get $manifest inputs] $settings $policy]
    set layers {}
    foreach layer [dict get $manifest routerMiddleware] {
        lappend layers [bind_hooks $layer $config $commandAdapter]
    }
    set routes {}
    set paths {}
    set rootMethods {}
    foreach route [dict get $manifest routes] {
        set suffix [dict get $route path]
        set path $prefix$suffix
        if {$path eq {}} {set path /}
        dict set paths $path 1
        # At the root, the bare index and its trailing-slash alias are the same URL.
        if {$prefix eq {} && $path eq "/"} {
            set signature {}
            foreach key {handler enter_proc leave_proc when access operations} {
                if {[dict exists $route $key]} {dict set signature $key [dict get $route $key]}
            }
            set verbs [lsort [dict get $route methods]]
            dict set signature methods $verbs
            if {($verbs eq "ANY" && [dict size $rootMethods] && ![dict exists $rootMethods ANY]) ||
                ($verbs ne "ANY" && [dict exists $rootMethods ANY])} {error "conflicting root routes for ANY /"}
            set alias false
            foreach method $verbs {
                if {[dict exists $rootMethods $method]} {
                    if {[dict get $rootMethods $method] ne $signature} {error "conflicting root routes for $method /"}
                    set alias true
                }
                dict set rootMethods $method $signature
            }
            if {$alias} continue
        }
        if {[dict exists $route when]} {
            set when [dict get $route when]
            if {[dict exists $when contains]} {
                set match [dict get $when contains]
                set members [lmap item [split [dict get $inputs [dict get $match input]] ,] {string trim $item}]
                if {[dict get $match value] ni $members} continue
            } elseif {![any_true $inputs [dict get $when anyTrue]]} continue
        }
        set options [dict create -strict [dict get $manifest router strict]]
        foreach hook {enter_proc leave_proc} {
            if {[dict exists $route $hook]} {
                dict set options -$hook [bind [dict get $route $hook] $config $commandAdapter]
            }
        }
        lappend routes [dict create id [dict get $route id] methods [dict get $route methods] path $path \
            handler [bind [dict get $route handler] $config $commandAdapter] options $options]
    }
    return [dict create paths [dict keys $paths] middleware $layers routes $routes]
}

# Check reserved paths before applying a plan to the supplied native router.
proc ::ttrek::web::core::install {router plan {handlerWrapper {}}} {
    foreach path [dict get $plan paths] {
        if {[dict get [$router match GET $path] statusCode] != 404} {error "route already mounted: $path"}
    }
    foreach layer [dict get $plan middleware] {$router add_middleware {*}$layer}
    foreach route [dict get $plan routes] {
        set handler [dict get $route handler]
        if {[llength $handlerWrapper]} {set handler [list {*}$handlerWrapper $handler]}
        $router add [dict get $route methods] [dict get $route path] $handler {*}[dict get $route options]
    }
}
::ttrek::web::core::register ttrek-web-core [file dirname [file dirname [file normalize [info script]]]]
package provide ttrek-web-core 0.3.4
