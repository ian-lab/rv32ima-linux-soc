connect -host 127.0.0.1 -port 3212
targets -set -nocase -filter {name =~ "*APU*"}
proc rd32 {a} {
    if {[catch {set v [mrd -force $a]} e]} { return "ERR" }
    return [string trim $v]
}
set base 0x1003A800
for {set off 0} {$off < 0x600} {incr off 16} {
    set line [format "M%03X:" $off]
    for {set w 0} {$w < 16} {incr w 4} {
        set v [rd32 [format "0x%08X" [expr {$base + $off + $w}]]]
        # v looks like "10039C00:   XXXXXXXX"; keep only the value
        set idx [string last ":" $v]
        if {$idx >= 0} { set v [string trim [string range $v [expr {$idx+1}] end]] }
        append line " " $v
    }
    puts $line
}
exit
