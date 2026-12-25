package require tpersist 0.1.14

namespace eval ::ttrek::web::support_ids {
    namespace import ::tpersist::db_*
    variable schemaFile [file join [file dirname [file dirname [info script]]] sql support-ids.json]
}

# Provision the private counter table on the host's connection.
proc ::ttrek::web::support_ids::initdb {db {schema {}}} {
    variable schemaFile
    set table [lindex [dict get [db_read_schema $schemaFile] tables] 0]
    if {$schema ne {}} {dict set table schema $schema}
    db_create_table $db $table -if_not_exists true
}

# The host supplies the database, app scope and optional PostgreSQL schema.
proc ::ttrek::web::support_ids::allocate {db scope schema type args} {
    if {![regexp {^[a-z][a-z0-9_]{0,63}$} $type]} {
        throw {TTREK DATA 400} {Expected a support ID type of 1 to 64 lowercase letters, digits or underscores starting with a letter}
    }
    set digits 9
    set prefix {}
    while {[llength $args]} {
        set args [lassign $args flag]
        switch -exact -- $flag {
            -short {
                if {$digits == 4} {throw {TTREK DATA 400} {Duplicate -short option}}
                set digits 4
            }
            -prefix {
                if {$prefix ne {}} {throw {TTREK DATA 400} {Duplicate -prefix option}}
                set args [lassign $args prefix]
                if {![regexp {^[A-Za-z][A-Za-z0-9]{0,31}$} $prefix]} {
                    throw {TTREK DATA 400} {Expected a support ID prefix of 1 to 32 ASCII letters or digits starting with a letter}
                }
            }
            default {throw {TTREK DATA 400} {Expected support_id type ?-prefix text? ?-short?}}
        }
    }

    set table ttrek_support_id_sequences
    if {$schema ne {}} {set table [db_table $table -schema $schema]}
    set keys [dict create app_scope $scope id_type $type]
    # The increment locks this type's row through the width check. A mismatch
    # or exhausted range rolls back even if the caller catches the error.
    set number [db_transaction $db {
        set issued [db_increment $db $table $keys issued -initial [dict create digits $digits] \
            -types {app_scope text id_type text digits integer}]
        if {$issued > 1} {
            set query [db_where [db_select $table -columns digits] -expr {app_scope=:app_scope AND id_type=:id_type}]
            set row [lindex [dict get [db_execute $db $query -params $keys] rows] 0]
            if {[dict get $row digits] != $digits} {
                throw {TTREK DATA 409} "Support ID type '$type' already uses [dict get $row digits] digits"
            }
        }
        set first [expr {10 ** ($digits - 1)}]
        if {$issued > 9 * $first} {throw {TTREK DATA 409} "Support ID range exhausted for '$type'"}
        expr {$first + $issued - 1}
    }]
    if {$digits == 9} {
        set number "[string range $number 0 2]-[string range $number 3 5]-[string range $number 6 8]"
    }
    if {$prefix ne {}} {return "$prefix-$number"}
    return $number
}

package provide ttrek-web-core::support-ids 0.3.4
