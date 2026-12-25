if {![package vsatisfies [package provide Tcl] 8.6-10]} {return}
package ifneeded ttrek-web-core 0.3.4 [list source [file join $dir library ttrek-web-core.tcl]]
package ifneeded ttrek-web-core::support-ids 0.3.4 [list source [file join $dir library support-ids.tcl]]
