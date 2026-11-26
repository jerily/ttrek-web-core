if {![package vsatisfies [package provide Tcl] 8.6-10]} {return}
package ifneeded ttrek-web-core 0.1.1 [list source [file join $dir library ttrek-web-core.tcl]]
