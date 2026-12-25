# Copyright Jerily LTD. All Rights Reserved.
# SPDX-FileCopyrightText: 2026 Neofytos Dimitriou (neo@jerily.cy)

proc ::ttrek::web::core::response {status body {type {text/html; charset=utf-8}}} {
    # no-referrer makes browsers send Origin: null on form POSTs, which fails
    # our origin check. same-origin preserves it without sending external referrers.
    dict create statusCode $status body $body headers [dict create content-type $type \
        cache-control no-store x-content-type-options nosniff referrer-policy same-origin \
        content-security-policy {default-src 'self'; style-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'self'; frame-ancestors 'none'}]
}

proc ::ttrek::web::core::header {request name} {
    if {[dict exists $request headers]} {
        dict for {key value} [dict get $request headers] {if {[string equal -nocase $key $name]} {return $value}}
    }
    return {}
}

proc ::ttrek::web::core::decode {value} {
    set value [string map {+ { }} $value]
    set bytes {}
    for {set i 0} {$i < [string length $value]} {incr i} {
        set character [string index $value $i]
        if {$character eq "%"} {
            set hex [string range $value [expr {$i+1}] [expr {$i+2}]]
            if {![regexp {^[a-fA-F0-9]{2}$} $hex]} {http_error 400 "Invalid percent encoding."}
            append bytes [binary format H2 $hex]
            incr i 2
        } else {append bytes [encoding convertto utf-8 $character]}
    }
    if {[catch {encoding convertfrom utf-8 $bytes} text] || [encoding convertto utf-8 $text] ne $bytes || [string first \x00 $text] >= 0} {
        http_error 400 "Invalid UTF-8 form."
    }
    return $text
}

proc ::ttrek::web::core::form {request {maximum 32768}} {
    if {[string tolower [string trim [lindex [split [header $request content-type] {;}] 0]]] ne "application/x-www-form-urlencoded"} {http_error 415 "Use URL-encoded form data."}
    if {![dict exists $request body]} {http_error 400 "Missing form body."}
    set body [dict get $request body]
    if {[string length $body] > $maximum} {http_error 413 "Form too large."}
    if {[dict exists $request isBase64Encoded] && [dict get $request isBase64Encoded]} {
        if {[catch {binary decode base64 -strict $body} body]} {http_error 400 "Invalid body."}
    }
    set fields {}
    foreach pair [split $body &] {
        set at [string first = $pair]
        if {$at < 1} {http_error 400 "Invalid form field."}
        set key [decode [string range $pair 0 [expr {$at-1}]]]
        if {[dict exists $fields $key]} {http_error 400 "Duplicate form field."}
        dict set fields $key [decode [string range $pair [expr {$at+1}] end]]
    }
    return $fields
}

proc ::ttrek::web::core::read_text {filename} {
    set f [open $filename r]
    try {fconfigure $f -encoding utf-8; read $f} finally {close $f}
}

proc ::ttrek::web::core::read_operations {filename overrides} {
    set document [::tjson::parse [read_text $filename]]
    try {
        dict for {path limits} $overrides {
            set node [lindex [::tjson::query $document $path] 0]
            dict for {name value} $limits {
                ::tjson::replace_item_in_object $node $name [list N $value]
            }
        }
        set operations {}
        foreach node [::tjson::get_child_items $document] {
            dict set operations [::tjson::get_string $node] [::tjson::to_json $node]
        }
        return $operations
    } finally {::tjson::destroy $document}
}

proc ::ttrek::web::core::http_error {status message} {
    return -code error -errorcode [list WEB CORE $status] $message
}

# Hosts fix the session provider and HTTP request before aliasing this into a child.
proc ::ttrek::web::core::safe_interp_csrf {provider request context operation args} {
    switch -- $operation {
        issue {
            if {[llength $args]} {http_error 400 "Expected csrf issue."}
            return [{*}$provider issue $request $context {}]
        }
        verify {
            if {[llength $args] != 1} {http_error 400 "Expected csrf verify token."}
            set submitted [lindex $args 0]
            if {$submitted eq {} || [string length $submitted] > 256} {return 0}
            return [{*}$provider verify $request $context $submitted]
        }
        default {http_error 400 "Unknown csrf operation."}
    }
}

# Build a form submission while retaining the host's session, method, origin and context.
proc ::ttrek::web::core::handler_form {request fields} {
    if {[dict get $request method] ne "POST"} {throw {TTREK DATA 403} "A writable POST is required."}
    package require http
    dict for {key value} [dict getdef $request headers {}] {
        if {[string equal -nocase $key content-type]} {dict unset request headers $key}
    }
    dict set request headers content-type application/x-www-form-urlencoded
    dict set request body [::http::formatQuery {*}$fields]
    dict set request isBase64Encoded false
    return $request
}

# Bind request arguments without evaluating a provider on redirects or assets.
proc ::ttrek::web::core::bind_layout_context {config request context} {
    if {[dict getdef $config -layout-context {}] ne {}} {
        dict lappend config -layout-context $request $context
    }
    return $config
}

# The host supplies reserved layout fields once when rendering a complete page.
proc ::ttrek::web::core::page_layout {fields requestContext} {
    if {[dict exists $requestContext layout_fields]} {
        set layout [lindex [dict getdef $fields layout {M {}}] 1]
        dict set fields layout [list M [dict merge $layout [dict get $requestContext layout_fields]]]
    }
    return $fields
}

# Merge a mount's trusted presentation callback only at a full-page render.
proc ::ttrek::web::core::layout_fields {fields callback args} {
    if {$callback eq {}} {return $fields}
    dict merge $fields [{*}$callback {*}$args]
}
