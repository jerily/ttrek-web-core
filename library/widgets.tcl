# The widget() macro is shared by native package pages and hosted layouts.
proc ::ttrek::web::core::widget_templates {} {
    variable widgetTemplates
    if {![info exists widgetTemplates]} {
        set root [file join [directory ttrek-web-core] templates]
        set widgetTemplates [dict create widgets.jinja [read_text [file join $root widgets.jinja]] \
            i18n-edit.jinja [read_text [file join $root i18n-edit.jinja]] \
            page-assets.jinja [read_text [file join $root page-assets.jinja]]]
    }
    package require ttrek-web-components 0.1.1
    dict replace $widgetTemplates icons.jinja [::ttrek::web::components::icon_template]
}

# Add a child widget's rendered HTML to the current native presentation.
proc ::ttrek::web::core::place_widget {fieldsVar key html} {
    upvar 1 $fieldsVar fields
    set slots [lindex [dict getdef $fields package_widgets {M {}}] 1]
    dict set slots $key [list S $html]
    dict set fields package_widgets [list M $slots]
}

# Access declarations use the same rules on routes and widgets.
proc ::ttrek::web::core::parse_access {id node} {
    set access [fields $node {} {signedIn BOOL permission S}]
    if {[dict size $access] != 1} {error "invalid access rule for $id"}
    set rule [::tjson::typed_to_simple $node]
    if {[dict exists $rule signedIn] && ![dict get $rule signedIn]} {error "signedIn must be true"}
    if {[dict exists $rule permission] && ![regexp {^[a-z][a-z0-9_.:-]{0,127}$} [dict get $rule permission]]} {
        error "invalid permission for $id"
    }
    return $rule
}

proc ::ttrek::web::core::widget_name {value} {
    if {![regexp {^[a-z][a-z0-9_]*$} $value]} {error "invalid widget name: $value"}
    return $value
}

proc ::ttrek::web::core::validate_integer_bounds {name property} {
    foreach key {default minimum maximum} {
        if {[dict exists $property $key] && ![regexp {^-?(0|[1-9][0-9]*)$} [dict get $property $key]]} {
            error "expected integer $key for $name"
        }
    }
    foreach {low high} {minimum maximum minimum default default maximum} {
        if {[dict exists $property $low] && [dict exists $property $high] &&
            [dict get $property $low] > [dict get $property $high]} {error "invalid bounds for $name"}
    }
}

# A property is required unless its declaration supplies a default.
proc ::ttrek::web::core::widget_properties {node} {
    set result {}
    dict for {name declaration} [lindex $node 1] {
        widget_name $name
        set property [::tjson::typed_to_simple $declaration]
        switch -- [dict get $property type] {
            string {fields $declaration {type S} {default S}}
            integer {
                fields $declaration {type S} {default N minimum N maximum N}
                validate_integer_bounds $name $property
            }
            default {error "invalid widget property type for $name"}
        }
        dict set result $name $property
    }
    return $result
}

proc ::ttrek::web::core::parse_widgets {node} {
    set spec [fields $node {namespace S elements M}]
    set scope [widget_name [lindex [dict get $spec namespace] 1]]
    set elements {}
    dict for {name declaration} [lindex [dict get $spec elements] 1] {
        widget_name $name
        set entry [fields $declaration {template S} {properties M access M prepare L query L format L catalog S}]
        set template [lindex [dict get $entry template] 1]
        if {![regexp {^([a-zA-Z0-9_-]+/)*[a-zA-Z0-9_-]+(\.[a-zA-Z0-9_-]+)*\.jinja$} $template]} {
            error "invalid widget template: $template"
        }
        set element [dict create template $template properties {} access {}]
        if {[dict exists $entry prepare] == [dict exists $entry query] ||
            [dict exists $entry query] != [dict exists $entry format]} {
            error "$scope/$name requires prepare or query and format"
        }
        foreach key {prepare query format} {
            if {[dict exists $entry $key]} {dict set element $key [command [dict get $entry $key]]}
        }
        if {[dict exists $entry catalog]} {dict set element catalog [widget_name [lindex [dict get $entry catalog] 1]]}
        if {[dict exists $entry properties]} {
            dict set element properties [widget_properties [dict get $entry properties]]
        }
        if {[dict exists $entry access]} {dict set element access [parse_access $scope/$name [dict get $entry access]]}
        dict set elements $name $element
    }
    return [dict create namespace $scope elements $elements]
}
