# Validate one manifest's declarations before merging multiple mount instances.
proc ::ttrek::web::core::bundle_names {node} {
    lassign $node type entries
    if {$type ne "L"} {error "assetBundles must be an array"}
    set names {}
    foreach entry $entries {
        lassign $entry type name
        if {$type ne "S" || ![regexp {^[a-z][a-z0-9-]*$} $name] || $name in $names} {
            error "assetBundles must contain distinct bundle names"
        }
        lappend names $name
    }
    return $names
}

# Discover package requirements from their installed metadata without opening mounts.
proc ::ttrek::web::core::bundle_selection {document packages} {
    set names [bundle_names [dict getdef [lindex $document 1] assetBundles {L {}}]]
    foreach package [lsort -unique $packages] {
        foreach name [dict getdef [manifest $package] assetBundles {}] {
            if {$name ni $names} {lappend names $name}
        }
    }
    if {[llength $names]} {
        package require ttrek-web-components 0.1.1
        set available [::ttrek::web::components::names]
        foreach name $names {
            if {$name ni $available} {error "Unknown asset bundle: $name"}
        }
    }
    return $names
}

# Both page renderers expose the same typed layout.css and layout.js entries.
proc ::ttrek::web::core::bundle_entries {name descriptor} {
    set result {}
    foreach url [dict get $descriptor css] {
        lappend result [dict create bundle $name name [list S $name] url [list S $url]]
    }
    if {[dict exists $descriptor module]} {
        lappend result [dict create bundle $name name [list S $name] url [list S [dict get $descriptor module]] module {BOOL 1}]
    }
    return $result
}

# Preserve registration order when a native page and its layout request the same asset.
proc ::ttrek::web::core::merge_page_assets {layout entries} {
    set seen {}
    foreach kind {css js} {
        lassign [dict getdef $layout $kind {L {}}] type assets
        foreach item $assets {
            set asset [lindex $item 1]
            dict set seen [list [dict get $asset url] [dict getdef $asset module {}]] 0
        }
        set byKind($kind) $assets
    }
    foreach asset $entries {
        set key [list [dict get $asset url] [dict getdef $asset module {}]]
        set bundled [dict exists $asset bundle]
        # Preserve independently named ordinary files. Bundles deduplicate by
        # URL and script mode even if a layout also adds the file explicitly.
        if {[dict exists $seen $key] && ($bundled || [dict get $seen $key])} continue
        dict set seen $key $bundled
        dict unset asset bundle
        set kind [expr {[dict exists $asset module] ? "js" : "css"}]
        lappend byKind($kind) [list M $asset]
    }
    foreach kind {css js} {dict set layout $kind [list L $byKind($kind)]}
    return $layout
}

proc ::ttrek::web::core::page_bundle {fields name} {
    package require ttrek-web-components 0.1.1
    set entries [bundle_entries $name [::ttrek::web::components::resolve $name]]
    set layout [lindex [dict getdef $fields layout {M {}}] 1]
    dict set fields layout [list M [merge_page_assets $layout $entries]]
    return $fields
}

# The catalog is shared by every native mount on a router. Let the router own
# its registration so destroying the router also releases all related state.
proc ::ttrek::web::core::install_component_routes {router} {
    set expression /_ttrek/components/:file
    set handler ::ttrek::web::core::component_response
    set existing [$router match GET /_ttrek/components/probe.js]
    if {[dict get $existing statusCode] != 404} {
        if {[dict getdef $existing expression {}] eq $expression && [dict getdef $existing handler {}] eq $handler} {return}
        error "Route already mounted under /_ttrek/components/"
    }
    package require ttrek-web-components 0.1.1
    $router add {GET HEAD} $expression $handler -strict true
}

proc ::ttrek::web::core::component_response {request context params} {
    if {[dict get $request method] ni {GET HEAD}} {
        set result [response 405 {Method not allowed.} text/plain]
        dict set result headers allow {GET, HEAD}
        return $result
    }
    try {
        set asset [::ttrek::web::components::asset [dict get $params file]]
    } trap {TTREK COMPONENTS NOT_FOUND} {} {
        return [response 404 {Asset not found.} text/plain]
    }
    set result [response 200 {} [dict get $asset type]]
    dict set result headers cache-control {public, max-age=31536000, immutable}
    if {[dict get $request method] ne "HEAD"} {
        dict set result body [binary encode base64 -maxlen 0 [dict get $asset body]]
        dict set result isBase64Encoded true
    }
    return $result
}

# Generated revisions record exact ttrek dependency versions. Applications
# which rely on the installer's range selection use the current catalog.
proc ::ttrek::web::core::component_version {root} {
    set file [file join $root ttrek.json]
    if {![file isfile $file]} {return {}}
    set spec [::tjson::json_to_typed [read_text $file]]
    set deps [lindex [dict getdef [lindex $spec 1] dependencies {M {}}] 1]
    lassign [dict getdef $deps ttrek-web-components {S {}}] type pin
    if {$type ne "S"} {error "Expected a ttrek-web-components version string in ttrek.json"}
    if {[regexp {^=?([0-9]+\.[0-9]+\.[0-9]+)$} $pin -> version]} {return $version}
    if {[string match =* $pin]} {error "Invalid component catalog version in ttrek.json: $pin"}
    return {}
}

# Supply transient URLs at render time. Templates and their compiled macros
# can be shared by multiple revisions of the same application.
proc ::ttrek::web::core::browser_fields {fields} {
    set fields [::ttrek::web::cdn::fields $fields]
    if {[package provide ttrek-web-components] ne {} &&
        "drag-and-drop" in [::ttrek::web::components::names]} {
        set module [dict get [::ttrek::web::components::resolve drag-and-drop] module]
        dict set fields ttrek_drag_module [list S $module]
    }
    return $fields
}
