# A screen of density 2: the pictures of the list and of the Drawing page
# have 2 device px in one px, and then 1 after a move to another screen.
update
set after 0
proc out {} {
    set img [.body.browse.grid.t_ACHARE02 cget -image]
    return "[$img cget -density] [image width $img] [dict get [symbology::drawing::values symbol] ratio] [symbology::lab::Ratio]"
}
for {set i 0} {$i < 20} {incr i} {after 20 {incr after}; vwait after; update}
puts "start [out]"
symbology::params screen 1
symbology::browse::screen
symbology::drawing::screen 2 1
for {set i 0} {$i < 20} {incr i} {after 20 {incr after}; vwait after; update}
puts "moved [out]"
