# Extension points are names in the application composition, independent of URLs.
proc ::ttrek::web::core::placement_point {name} {
    regexp {^[a-z][a-z0-9_]*/([a-z][a-z0-9_.]*|@mount)$} $name
}

proc ::ttrek::web::core::parse_placements {node} {
    if {[lindex $node 0] ne "L"} {error "placements must be an array"}
    set result {}
    foreach item [lindex $node 1] {
        set routeType [lindex [dict getdef [lindex $item 1] route {}] 0]
        if {$routeType ni {{} S M}} {error "Invalid placement route"}
        set spec [fields $item {into L} [dict create widget S route $routeType labelKey S display S order N enabled BOOL]]
        set entry [::tjson::typed_to_simple $item]
        if {[dict exists $entry widget] == [dict exists $entry route]} {error "Place exactly one widget or route"}
        set points [strings [dict get $spec into]]
        if {![llength $points]} {error "A placement needs a destination"}
        foreach point $points {if {![placement_point $point]} {error "Invalid extension point: $point"}}
        if {[dict exists $entry widget]} {
            if {![regexp {^[a-z][a-z0-9_]*/[a-z][a-z0-9_]*$} [dict get $entry widget]]} {error "Invalid placement widget"}
        } else {
            if {[dict exists $entry display]} {error "Only widgets have a display mode"}
            set id [dict get $entry route]
            if {$routeType eq "M"} {
                fields [dict get $spec route] {mount S id S}
                if {![regexp {^[a-z][a-z0-9_]{0,31}$} [dict get $id mount]]} {error "Invalid route mount ID"}
                set id [dict get $id id]
            }
            if {![regexp {^[a-z][a-z0-9_.-]*$} $id]} {error "Invalid placement route ID"}
        }
        if {[dict exists $entry labelKey] && ![regexp {^[a-z][a-z0-9_]*:[a-z][a-z0-9_]*$} [dict get $entry labelKey]]} {
            error "Invalid placement labelKey"
        }
        if {[dict getdef $entry display detail] ni {detail inline}} {error "Invalid widget display mode"}
        set order [dict getdef $entry order 100]
        if {![string is entier -strict $order] || $order < -2147483648 || $order > 2147483647} {error "Invalid placement order"}
        lappend result $entry
    }
    return $result
}

# App-owned copy travels with the compiled plan, including on hosted workers.
proc ::ttrek::web::core::placement_copy {owner label root} {
    set result [dict create owner $owner labelKey $label]
    if {$owner ne "app" || $root eq {}} {return $result}
    lassign [split $label :] catalog name
    set entries [dict get [::tjson::json_to_simple [read_text [file join $root i18n $catalog.json]]] entries]
    foreach entry $entries {
        if {[dict get $entry key] eq $name} {
            dict set result translations [dict get $entry translations]
            return $result
        }
    }
    error "Unknown app placement label: $label"
}

# Compile both hosts' indices from the same document. Mount IDs bind qualified
# route references. Provider keys bind the widget registry's instance namespaces.
proc ::ttrek::web::core::placement_plan {document mounts settings {root {}}} {
    set app [::tjson::typed_to_simple $document]
    set ids {}
    set mountIds {}
    foreach mount [dict getdef $app mounts {}] {
        if {![dict exists $mount id]} continue
        set id [dict get $mount id]
        set provider [dict get $mount package]
        if {[dict exists $mounts $provider@$id]} {append provider @$id}
        dict set ids $id $provider
        dict set mountIds $provider $id
    }
    set routes {}
    set widgets {}
    set points {}
    set defaults {}
    set consoles {}
    foreach route [dict getdef $app routes {}] {dict set routes app [dict get $route id] $route}
    dict for {provider prefix} $mounts {
        lassign [split $provider @] package instance
        set manifest [manifest $package]
        set id [dict getdef $mountIds $provider $instance]
        set config [dict getdef $settings $provider {}]
        if {$package eq "ttrek-web-admin-console"} {
            if {$id eq {}} {set id admin}
            set gate [dict getdef $config entry_permission admin_dashboard.manage]
            if {![regexp {^[a-z][a-z0-9_.:-]{0,127}$} $gate]} {error "Expected a concrete console entry_permission"}
            set title [dict getdef $config title_key admin_console:dashboard]
            if {![regexp {^[a-z][a-z0-9_]*:[a-z][a-z0-9_]*$} $title]} {error "Invalid console title_key"}
            set titleOwner [expr {[string match admin_console:* $title] ? $package : "app"}]
            dict set consoles console/$id [dict merge [placement_copy $titleOwner $title $root] [dict create prefix $prefix access [dict create permission $gate]]]
        }
        dict for {point kind} [dict getdef $manifest extensionPoints {}] {
            set point [string map [list @mount $id] $point]
            if {![placement_point $point] || [dict exists $points $point]} {error "Invalid or duplicate extension point: $point"}
            dict set points $point $kind
        }
        set namespace [dict getdef $manifest widgets namespace {}]
        set qualified $namespace
        if {$instance ne {}} {append qualified _$instance}
        dict for {name widget} [dict getdef $manifest widgets elements {}] {
            dict set widgets $qualified/$name [dict merge $widget [dict create owner $package]]
        }
        # route_plan binds only metadata. It observes conditional routes and mount prefixes.
        set plan [route_plan $manifest $prefix {} $config]
        set declarations {}
        foreach route [dict get $manifest routes] {dict set declarations [dict get $route id] $route}
        foreach route [dict get $plan routes] {
            set routeId [dict get $route id]
            dict set route access [dict getdef $declarations $routeId access {}]
            if {$package eq "ttrek-web-admin-console" && $routeId in {home home.slash detail}} {
                dict set route access [dict get $consoles console/$id access]
            }
            dict set routes $provider $routeId $route
        }
        foreach entry [dict getdef $manifest placements {}] {
            if {$instance ne {} && [dict exists $entry widget] && [string match $namespace/* [dict get $entry widget]]} {
                dict set entry widget $qualified/[lindex [split [dict get $entry widget] /] 1]
            }
            if {$package eq "ttrek-web-admin-console" && [dict getdef $entry route {}] eq "home"} {dict set entry labelKey $title}
            lappend defaults [list $provider $entry]
        }
    }
    set appItems [parse_placements [dict getdef [lindex $document 1] placements {L {}}]]
    set index {}
    foreach pair [concat $defaults [lmap entry $appItems {list app $entry}]] {
        lassign $pair owner entry
        foreach point [dict get $entry into] {
            if {![dict exists $points $point]} {
                if {$owner eq "app"} {error "Unknown placement destination: $point"}
                continue
            }
            if {[dict exists $entry widget]} {
                set key [dict get $entry widget]
                if {[dict get $points $point] ne "dashboard" || ![dict exists $widgets $key]} {error "Invalid widget $key for $point"}
                set widget [dict get $widgets $key]
                if {![dict exists $widget access permission]} {error "Console widget $key needs a permission"}
                dict for {prop spec} [dict get $widget properties] {
                    if {![dict exists $spec default]} {error "Placed widget $key requires property $prop"}
                }
                if {![dict exists $consoles $point]} {error "A dashboard widget needs a console destination: $point"}
                set item [dict create widget $key access [dict get $widget access] display [dict getdef $entry display detail]]
                dict set item href [dict get $consoles $point prefix]/widgets/$key
            } else {
                set ref [dict get $entry route]
                set source $owner
                if {[llength $ref] > 1} {
                    set mount [dict get $ref mount]
                    if {![dict exists $ids $mount]} {error "Unknown route mount: $mount"}
                    set source [dict get $ids $mount]
                    set ref [dict get $ref id]
                }
                if {![dict exists $routes $source $ref]} {error "Unknown placement route: $source/$ref"}
                set route [dict get $routes $source $ref]
                set path [dict get $route path]
                if {"GET" ni [dict get $route methods] || ![regexp {^/(?:[A-Za-z0-9_./~-]*)$} $path] ||
                    [string match //* $path] || [regexp {(^|/)\.\.?(/|$)} $path]} {error "Placement requires a literal local GET route: $ref"}
                set key route:$source/$ref
                set item [dict create href $path access [dict getdef $route access {}] display link]
            }
            if {![dict getdef $entry enabled true]} {dict unset index $point $key; continue}
            set previous [dict getdef $index $point $key {}]
            set label [dict getdef $entry labelKey [dict getdef $previous labelKey {}]]
            if {$label eq {}} {error "Missing placement labelKey: $key"}
            set labelOwner [dict getdef $previous owner [lindex [split $owner @] 0]]
            if {[dict exists $entry labelKey]} {set labelOwner [lindex [split $owner @] 0]}
            if {$labelOwner eq "ttrek-web-admin-console" && ![string match admin_console:* $label]} {set labelOwner app}
            if {$labelOwner eq "app" && [dict exists $entry widget]} {
                set package [dict get $widgets $key owner]
                set page [lindex [split $label :] 0]
                if {[file isfile [file join [directory $package] i18n $page.json]]} {set labelOwner $package}
            }
            set item [dict merge $item [placement_copy $labelOwner $label $root]]
            if {[dict exists $item widget] && ![dict exists $entry display] && [dict exists $previous display]} {
                dict set item display [dict get $previous display]
            }
            dict set item order [dict getdef $entry order [dict getdef $previous order 100]]
            dict set index $point $key $item
        }
    }
    return [dict create items $index consoles $consoles]
}


# Filtering uses the same live access callback as the widget renderer.
proc ::ttrek::web::core::visible_placements {point request context authorize} {
    set ordered {}
    set access {}
    set items [dict getdef $context placement_plan items $point {}]
    foreach key [lsort [dict keys $items]] {
        set item [dict get $items $key]
        if {[dict exists $item widget] && [dict exists $context placement_elements] &&
            ![dict exists $context placement_elements [dict get $item widget]]} continue
        set rule [dict get $item access]
        if {$rule ne {}} {
            if {![dict exists $access $rule]} {dict set access $rule [{*}$authorize $rule $request $context]}
            if {![dict get $access $rule]} continue
        }
        lappend ordered [list [dict get $item order] $key $item]
    }
    set result {}
    foreach row [lsort -integer -index 0 $ordered] {dict set result [lindex $row 1] [lindex $row 2]}
    return $result
}

proc ::ttrek::web::core::placement_label {item context} {
    lassign [split [dict get $item labelKey] :] page key
    set owner [dict get $item owner]
    if {$owner ne "app"} {
        return [lindex [dict get [::ttrek::web::i18n::labels $owner $page $context] $key] 1]
    }
    set translations [dict getdef $item translations {}]
    set mount [dict getdef $context i18n_mount {-locales en}]
    if {[dict exists $mount -store]} {
        foreach entry [::ttrek::web::i18n::published_entries [dict get $mount -store] $page] {
            if {[dict get $entry key] eq $key} {set translations [dict merge $translations [dict get $entry translations]]; break}
        }
    }
    set preference [::ttrek::web::i18n::maker_locales [dict get $mount -locales] [dict getdef $context i18n_locale {}]]
    set locale [::ttrek::web::i18n::selected_locale $translations [concat $preference en [dict keys $translations]]]
    return [dict get $translations $locale]
}

proc ::ttrek::web::core::placement_links {point request context authorize} {
    set links {}
    dict for {key item} [visible_placements $point $request $context $authorize] {
        lappend links [list M [dict create href [list S [dict get $item href]] label [list S [placement_label $item $context]]]]
    }
    return [list L $links]
}
