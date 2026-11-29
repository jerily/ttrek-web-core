# The safe interpreter supplies one value and an exact conversion name.
proc ::ttrek::web::core::safe_interp_json {subcommand value} {
    switch -- $subcommand {
        json_to_simple - json_to_typed {
            set node [::tjson::json_to_typed -maxbytes 1048576 -maxdepth 32 $value]
            if {$subcommand eq "json_to_simple"} {return [::tjson::typed_to_simple $node]}
            return $node
        }
        typed_to_json {return [encode_json $value]}
        default {error {expected json subcommand json_to_simple, json_to_typed or typed_to_json}}
    }
}

# Collect the strict JSONL encoder's UTF-8 output in memory.
proc ::ttrek::web::core::json_sink {operation channel args} {
    switch -- $operation {
        initialize {return {initialize finalize watch write}}
        write {
            set bytes [lindex $args 0]
            variable jsonBytes
            append jsonBytes($channel) $bytes
            return [string length $bytes]
        }
        finalize - watch {return}
    }
}

proc ::ttrek::web::core::encode_json {node} {
    variable jsonBytes
    set sink [chan create write ::ttrek::web::core::json_sink]
    set jsonBytes($sink) {}
    try {
        fconfigure $sink -translation binary -buffering none
        ::tjson::jsonl_puts $sink $node
        # The encoder validates the UTF-8 document and appends one record delimiter.
        return [encoding convertfrom utf-8 [string range $jsonBytes($sink) 0 end-1]]
    } finally {
        close $sink
        unset jsonBytes($sink)
    }
}
