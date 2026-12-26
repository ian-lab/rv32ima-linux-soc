connect -host 127.0.0.1 -port 3212
targets -set -nocase -filter {name =~ "*APU*"}
proc rd32 {a} {
    if {[catch {set v [mrd -force $a]} e]} { return "ERR:$e" }
    return [string trim $v]
}
array set cu {}
array set cp {}
for {set i 0} {$i < 120} {incr i} {
    set u [rd32 0x43C00014]
    set p [rd32 0x43C00018]
    incr cu($u)
    incr cp($p)
}
puts "=== UART_DBG histogram ==="
foreach k [array names cu] { puts "  $k x $cu($k)" }
puts "=== PLIC_DBG histogram ==="
foreach k [array names cp] { puts "  $k x $cp($k)" }
puts "=== PC samples ==="
for {set i 0} {$i < 20} {incr i} {
    puts "  P$i [rd32 0x43C00008]"
}
exit
