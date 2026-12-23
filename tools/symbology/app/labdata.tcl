# The data of the feature editor: the S-57 classes in groups, and the
# presets. A preset is a small set of features at one place.
#
#   symbology::labdata classes            ;# {GROUP {{CLASS NAME PRIMS} ...} ...}
#   symbology::labdata class CLASS        ;# {name N prims P group G}, or {}
#   symbology::labdata presets ?CLASS?    ;# the preset names, in order
#   symbology::labdata preset NAME        ;# {title T class C ground G zoom Z features F}
#   symbology::labdata related CLASS      ;# the classes that go with a class
#   symbology::labdata master CLASS       ;# 1 when the class has lights and topmarks
#   symbology::labdata equipment CLASS    ;# 1 when the class goes on a master
#
# PRIMS has the letters P (point), L (line), A (area), and S (soundings):
# the kinds of geometry that the editor offers. The first one is the
# default.
#
# Each feature of a preset is a list {CLASS PRIM ATTRS}. The first feature
# is the main one, and its class is the class of the preset. ATTRS has the
# S-57 acronyms and the values in the S-57 encoding: a list is "1,3".
#
# This file is pure Tcl 8.6, with no Tk and no file I/O.

namespace eval symbology::labdata {
    namespace export classes class presets preset related master equipment
    namespace ensemble create

    variable groups {
        "Lights and buoys" {
            LIGHTS {Light} P
            BOYLAT {Buoy, lateral} P
            BOYCAR {Buoy, cardinal} P
            BOYISD {Buoy, isolated danger} P
            BOYSAW {Buoy, safe water} P
            BOYSPP {Buoy, special purpose} P
            BOYINB {Buoy, installation} P
            BCNLAT {Beacon, lateral} P
            BCNCAR {Beacon, cardinal} P
            BCNISD {Beacon, isolated danger} P
            BCNSAW {Beacon, safe water} P
            BCNSPP {Beacon, special purpose} P
            LITFLT {Light float} P
            LITVES {Light vessel} P
            TOPMAR {Topmark} P
            DAYMAR {Daymark} P
            FOGSIG {Fog signal} P
            RTPBCN {Radar transponder beacon} P
            RETRFL {Retro-reflector} P
            RADRFL {Radar reflector} P
        }
        "Dangers" {
            WRECKS {Wreck} PA
            OBSTRN {Obstruction} PLA
            UWTROC {Underwater rock} P
            FSHFAC {Fishing facility} PLA
            HULKES {Hulk} PA
            WATTUR {Water turbulence} PLA
            SNDWAV {Sand waves} PLA
            WEDKLP {Weed or kelp} PA
            SPRING {Spring} P
            OILBAR {Oil barrier} L
            LOGPON {Log pond} PA
        }
        "Depths and seabed" {
            DEPARE {Depth area} A
            DEPCNT {Depth contour} L
            SOUNDG {Sounding} S
            DRGARE {Dredged area} A
            SWPARE {Swept area} A
            UNSARE {Unsurveyed area} A
            SBDARE {Seabed area} PLA
            TIDEWY {Tideway} LA
        }
        "Routes and tracks" {
            FAIRWY {Fairway} A
            RECTRC {Recommended track} LA
            NAVLNE {Navigation line} L
            DWRTCL {Deep water route centerline} L
            DWRTPT {Deep water route part} A
            TSSLPT {Traffic separation scheme lane} A
            TSSBND {Traffic separation scheme boundary} L
            TSSCRS {Traffic separation scheme crossing} A
            TSSRON {Traffic separation scheme roundabout} A
            TSELNE {Traffic separation line} L
            TSEZNE {Traffic separation zone} A
            ISTZNE {Inshore traffic zone} A
            PRCARE {Precautionary area} PA
            RCRTCL {Recommended route centerline} L
            RCTLPT {Recommended traffic lane part} PA
            TWRTPT {Two-way route part} LA
            FERYRT {Ferry route} LA
            RADLNE {Radar line} L
            RADRNG {Radar range} A
        }
        "Areas and limits" {
            RESARE {Restricted area} A
            ACHARE {Anchorage area} PA
            ACHBRT {Anchor berth} PA
            CTNARE {Caution area} PA
            DMPGRD {Dumping ground} PA
            MIPARE {Military practice area} PA
            SPLARE {Seaplane landing area} PA
            CBLARE {Cable area} A
            PIPARE {Pipeline area} PA
            MARCUL {Marine farm or culture} PLA
            FSHZNE {Fishery zone} A
            FSHGRD {Fishing ground} A
            OSPARE {Offshore production area} A
            PRDARE {Production or storage area} PA
            SUBTLN {Submarine transit lane} A
            ICNARE {Incineration area} PA
            CTSARE {Cargo transshipment area} PA
            HRBARE {Harbor area} A
            ADMARE {Administration area} A
            TESARE {Territorial sea area} A
            CONZNE {Contiguous zone} A
            EXEZNE {Exclusive economic zone} A
            COSARE {Continental shelf area} A
            CUSZNE {Custom zone} A
            FRPARE {Free port area} A
            STSLNE {Straight territorial sea baseline} L
            SEAARE {Sea area} PA
            ICEARE {Ice area} A
        }
        "Structures" {
            BRIDGE {Bridge} LAP
            PILPNT {Pile} P
            MORFAC {Mooring facility} PLA
            OFSPLF {Offshore platform} PA
            BERTHS {Berth} PLA
            SLCONS {Shoreline construction} LPA
            PONTON {Pontoon} LA
            DAMCON {Dam} LAP
            GATCON {Gate} PLA
            CAUSWY {Causeway} LA
            DYKCON {Dyke} LA
            CRANES {Crane} PA
            PYLONS {Pylon or bridge support} PA
            CBLSUB {Submarine cable} L
            CBLOHD {Overhead cable} L
            PIPSOL {Pipeline on the seabed or on land} LP
            PIPOHD {Overhead pipeline} L
            CONVYR {Conveyor} LA
            LOKBSN {Lock basin} A
            DRYDOC {Dry dock} A
            FLODOC {Floating dock} AL
            DOCARE {Dock area} A
            HRBFAC {Harbor facility} PA
            SMCFAC {Small craft facility} PA
        }
        "Land" {
            LNDARE {Land area} APL
            LNDMRK {Landmark} PLA
            BUISGL {Building, single} PA
            BUAARE {Built-up area} AP
            COALNE {Coastline} L
            LNDELV {Land elevation} PL
            LNDRGN {Land region} AP
            SILTNK {Silo or tank} PA
            FORSTC {Fortified structure} PLA
            FNCLNE {Fence or wall} L
            SLOTOP {Slope topline} L
            SLOGRD {Sloping ground} AP
            VEGATN {Vegetation} APL
            LAKARE {Lake} A
            RIVERS {River} LA
            CANALS {Canal} LA
            RAPIDS {Rapids} PLA
            WATFAL {Waterfall} PL
            AIRARE {Airport or airfield} AP
            RUNWAY {Runway} PLA
            ROADWY {Road} LPA
            RAILWY {Railway} L
            TUNNEL {Tunnel} LPA
            SQUARE {Square} PA
            CTRPNT {Control point} P
        }
        "Services and signals" {
            PILBOP {Pilot boarding place} PA
            RDOCAL {Radio calling-in point} PL
            RDOSTA {Radio station} P
            RADSTA {Radar station} P
            SISTAT {Signal station, traffic} P
            SISTAW {Signal station, warning} P
            CGUSTA {Coastguard station} P
            RSCSTA {Rescue station} P
            CHKPNT {Checkpoint} PA
            CURENT {Current} P
            TS_FEB {Tidal stream} PA
            DISMAR {Distance mark} P
            LOCMAG {Local magnetic anomaly} PLA
            MAGVAR {Magnetic variation} PLA
        }
        "About the chart data" {
            M_QUAL {Quality of data} A
            M_NSYS {Navigational system of marks} A
            M_COVR {Coverage} A
        }
    }

    # The classes that hold lights, topmarks, and other equipment.
    variable masters {BOYLAT BOYCAR BOYISD BOYSAW BOYSPP BOYINB BCNLAT BCNCAR
        BCNISD BCNSAW BCNSPP LITFLT LITVES LNDMRK PILPNT MORFAC OFSPLF BRIDGE
        BUISGL SILTNK SLCONS WRECKS OBSTRN}
    variable equipments {LIGHTS TOPMAR DAYMAR FOGSIG RTPBCN RETRFL RADRFL}

    variable presets {
        buoy-lateral-port-a {{Port buoy with topmark and light, IALA A} DEPMD 14 {
            {BOYLAT P {BOYSHP 2 CATLAM 1 COLOUR 3 MARSYS 1 OBJNAM {No 2}}}
            {TOPMAR P {TOPSHP 5 COLOUR 3}}
            {LIGHTS P {COLOUR 3 LITCHR 2 SIGGRP (2) SIGPER 6 VALNMR 4}}
        }}
        buoy-lateral-starboard-a {{Starboard buoy with topmark and light, IALA A} DEPMD 14 {
            {BOYLAT P {BOYSHP 1 CATLAM 2 COLOUR 4 MARSYS 1 OBJNAM {No 1}}}
            {TOPMAR P {TOPSHP 1 COLOUR 4}}
            {LIGHTS P {COLOUR 4 LITCHR 2 SIGGRP (1) SIGPER 4 VALNMR 4}}
        }}
        buoy-lateral-port-b {{Green can buoy with light, IALA B (Americas)} DEPMD 14 {
            {BOYLAT P {BOYSHP 2 CATLAM 1 COLOUR 4 MARSYS 2 OBJNAM {"7"}}}
            {LIGHTS P {COLOUR 4 LITCHR 2 SIGGRP (1) SIGPER 2.5 VALNMR 4}}
        }}
        buoy-lateral-starboard-b {{Red nun buoy, IALA B (Americas)} DEPMD 14 {
            {BOYLAT P {BOYSHP 1 CATLAM 2 COLOUR 3 MARSYS 2 OBJNAM {"8"}}}
        }}
        buoy-lateral-preferred {{Preferred channel buoy, red and green bands} DEPMD 14 {
            {BOYLAT P {BOYSHP 4 CATLAM 3 COLOUR 3,4,3 COLPAT 1 MARSYS 1}}
        }}
        buoy-cardinal-north {{North cardinal buoy with topmark and light} DEPMD 14 {
            {BOYCAR P {BOYSHP 4 CATCAM 1 COLOUR 2,6 COLPAT 1}}
            {TOPMAR P {TOPSHP 13 COLOUR 2}}
            {LIGHTS P {COLOUR 1 LITCHR 4 VALNMR 5}}
        }}
        buoy-cardinal-west {{West cardinal spar with topmark} DEPMD 14 {
            {BOYCAR P {BOYSHP 5 CATCAM 4 COLOUR 6,2,6 COLPAT 1}}
            {TOPMAR P {TOPSHP 10 COLOUR 2}}
        }}
        buoy-isolated-danger {{Isolated danger buoy with topmark and light} DEPMD 14 {
            {BOYISD P {BOYSHP 4 COLOUR 2,3,2 COLPAT 1}}
            {TOPMAR P {TOPSHP 4 COLOUR 2}}
            {LIGHTS P {COLOUR 1 LITCHR 2 SIGGRP (2) SIGPER 5}}
        }}
        buoy-safe-water {{Safe water buoy with topmark and light} DEPMD 14 {
            {BOYSAW P {BOYSHP 3 COLOUR 3,1 COLPAT 2}}
            {TOPMAR P {TOPSHP 3 COLOUR 3}}
            {LIGHTS P {COLOUR 1 LITCHR 12 SIGGRP (A) SIGPER 8}}
        }}
        buoy-special {{Special purpose buoy with topmark and light} DEPMD 14 {
            {BOYSPP P {BOYSHP 2 CATSPM 27 COLOUR 6}}
            {TOPMAR P {TOPSHP 7 COLOUR 6}}
            {LIGHTS P {COLOUR 6 LITCHR 2 SIGGRP (1) SIGPER 5}}
        }}
        buoy-installation {{Installation buoy} DEPMD 14 {
            {BOYINB P {BOYSHP 7 COLOUR 6 CATINB 1}}
        }}
        beacon-lateral-port {{Port lateral beacon with topmark and light} DEPVS 14 {
            {BCNLAT P {BCNSHP 1 CATLAM 1 COLOUR 3 MARSYS 1 OBJNAM {Quay end}}}
            {TOPMAR P {TOPSHP 5 COLOUR 3}}
            {LIGHTS P {COLOUR 3 LITCHR 2 SIGGRP (1) SIGPER 3 VALNMR 3}}
        }}
        beacon-lateral-daymark {{Beacon with a square daymark and a light, IALA B} DEPVS 14 {
            {BCNLAT P {BCNSHP 5 CATLAM 1 COLOUR 4 MARSYS 2 OBJNAM {Light 15}}}
            {DAYMAR P {TOPSHP 19 COLOUR 4}}
            {LIGHTS P {COLOUR 4 LITCHR 2 SIGGRP (1) SIGPER 4 HEIGHT 5 VALNMR 4}}
        }}
        beacon-cardinal-south {{South cardinal beacon with topmark} DEPVS 14 {
            {BCNCAR P {BCNSHP 3 CATCAM 3 COLOUR 6,2 COLPAT 1}}
            {TOPMAR P {TOPSHP 14 COLOUR 2}}
        }}
        beacon-isolated-danger {{Isolated danger beacon with topmark} DEPVS 14 {
            {BCNISD P {BCNSHP 3 COLOUR 2,3,2 COLPAT 1}}
            {TOPMAR P {TOPSHP 4 COLOUR 2}}
        }}
        beacon-special {{Special purpose beacon} DEPVS 14 {
            {BCNSPP P {BCNSHP 1 CATSPM 27 COLOUR 6}}
        }}
        light-all-around {{Light seen from all around} DEPMD 14 {
            {LIGHTS P {COLOUR 1 LITCHR 2 SIGGRP (2) SIGPER 6 HEIGHT 12 VALNMR 9 OBJNAM {Outer Light}}}
        }}
        light-sectors {{Light with green, white, and red sectors} DEPMS 13 {
            {LIGHTS P {COLOUR 4 SECTR1 30 SECTR2 90 LITCHR 8 SIGGRP (1) SIGPER 6 HEIGHT 18 VALNMR 8}}
            {LIGHTS P {COLOUR 1 SECTR1 90 SECTR2 120 LITCHR 8 SIGGRP (1) SIGPER 6 HEIGHT 18 VALNMR 12}}
            {LIGHTS P {COLOUR 3 SECTR1 120 SECTR2 180 LITCHR 8 SIGGRP (1) SIGPER 6 HEIGHT 18 VALNMR 8}}
        }}
        light-sector-one {{One red sector} DEPMS 13 {
            {LIGHTS P {COLOUR 3 SECTR1 45 SECTR2 135 LITCHR 1 VALNMR 6}}
        }}
        light-directional {{Directional light} DEPMS 13 {
            {LIGHTS P {CATLIT 1 COLOUR 1 ORIENT 45 LITCHR 7 SIGPER 4 VALNMR 10}}
        }}
        light-major {{Major light on a tower} LANDA 13 {
            {LNDMRK P {CATLMK 17 FUNCTN 33 CONVIS 1 COLOUR 1 OBJNAM {Head Light}}}
            {LIGHTS P {COLOUR 1 LITCHR 2 SIGGRP (1) SIGPER 10 HEIGHT 41 VALNMR 24}}
            {FOGSIG P {CATFOG 10 SIGGRP (2) SIGPER 30}}
        }}
        light-float {{Light float with a racon} DEPMD 14 {
            {LITFLT P {COLOUR 3 OBJNAM {North Float}}}
            {LIGHTS P {COLOUR 1 LITCHR 7 SIGPER 6 VALNMR 11}}
            {RTPBCN P {CATRTB 2 SIGGRP (K)}}
        }}
        wreck-dangerous {{Dangerous wreck, depth not known} DEPMS 14 {
            {WRECKS P {CATWRK 2 WATLEV 3}}
        }}
        wreck-sounded {{Wreck with a sounding of 4.2 m} DEPMS 14 {
            {WRECKS P {CATWRK 2 WATLEV 3 VALSOU 4.2 QUASOU 6 TECSOU 1}}
        }}
        wreck-hull {{Wreck that shows a part of its hull} DEPVS 14 {
            {WRECKS P {CATWRK 5 WATLEV 4}}
        }}
        wreck-safe {{Wreck that is not dangerous} DEPDW 14 {
            {WRECKS P {CATWRK 1 WATLEV 3 VALSOU 45}}
        }}
        obstruction-sounded {{Obstruction with a sounding of 3.5 m} DEPMS 14 {
            {OBSTRN P {CATOBS 1 WATLEV 3 VALSOU 3.5}}
        }}
        obstruction-foul {{Foul area} DEPMS 14 {
            {OBSTRN A {CATOBS 6 WATLEV 3}}
        }}
        rock-awash {{Rock awash} DEPVS 14 {
            {UWTROC P {WATLEV 5 VALSOU 0}}
        }}
        rock-covers {{Rock that covers and uncovers} DEPIT 14 {
            {UWTROC P {WATLEV 4 VALSOU -1}}
        }}
        rock-sounded {{Underwater rock with a sounding of 6 m} DEPMS 14 {
            {UWTROC P {WATLEV 3 VALSOU 6}}
        }}
        landmark-tower {{Conspicuous tower} LANDA 14 {
            {LNDMRK P {CATLMK 17 CONVIS 1 OBJNAM {Water Tower}}}
        }}
        landmark-church {{Church spire} LANDA 14 {
            {LNDMRK P {CATLMK 20 FUNCTN 20 CONVIS 1}}
        }}
        restricted-no-anchor {{Area where you must not anchor} DEPMS 14 {
            {RESARE A {RESTRN 1}}
        }}
        restricted-no-entry {{Restricted area, entry prohibited} DEPMS 14 {
            {RESARE A {CATREA 9 RESTRN 7}}
        }}
        anchorage {{Anchorage area} DEPMD 14 {
            {ACHARE A {CATACH 1 OBJNAM {Quarantine Anchorage}}}
        }}
        caution {{Caution area} DEPMS 14 {
            {CTNARE A {INFORM {Local magnetic anomaly}}}
        }}
        sounding {{Soundings of 4.2 m, 7 m, and 13 m} DEPMS 14 {
            {SOUNDG S {}}
        }}
        depth-shallow {{Depth area, 2 m to 5 m, over deep water} DEPDW 14 {
            {DEPARE A {DRVAL1 2 DRVAL2 5}}
        }}
        depth-contour {{Depth contour of 10 m, the safety contour} DEPMS 14 {
            {DEPCNT L {VALDCO 10}}
        }}
        dredged {{Dredged area, 9 m} DEPMS 14 {
            {DRGARE A {DRVAL1 9 DRVAL2 9}}
        }}
        fairway {{Fairway} DEPMD 14 {
            {FAIRWY A {OBJNAM {Main Channel} ORIENT 45 TRAFIC 4}}
        }}
        cable {{Submarine cable} DEPMD 14 {
            {CBLSUB L {CATCBL 1}}
        }}
        pipeline {{Pipeline on the seabed} DEPMD 14 {
            {PIPSOL L {CATPIP 6 PRODCT 1}}
        }}
        platform {{Offshore platform with a light} DEPDW 14 {
            {OFSPLF P {CATOFP 2 OBJNAM {Platform A}}}
            {LIGHTS P {COLOUR 1 LITCHR 12 SIGGRP (U) SIGPER 15}}
        }}
        mooring-dolphin {{Mooring dolphin} DEPVS 14 {
            {MORFAC P {CATMOR 1}}
        }}
        land {{Land area} DEPVS 14 {
            {LNDARE A {}}
        }}
    }

    # CLASS -> {name prims group}, made from the groups.
    variable index {}
}

proc symbology::labdata::Index {} {
    variable groups
    variable index
    if {$index eq ""} {
        dict for {group rows} $groups {
            foreach {class name prims} $rows {
                dict set index $class [dict create name $name prims $prims group $group]
            }
        }
    }
    return $index
}

proc symbology::labdata::classes {} {
    variable groups
    set out {}
    dict for {group rows} $groups {
        set list {}
        foreach {class name prims} $rows {lappend list [list $class $name $prims]}
        lappend out $group $list
    }
    return $out
}

proc symbology::labdata::class {class} {
    set index [Index]
    if {[dict exists $index $class]} {return [dict get $index $class]}
    return {}
}

proc symbology::labdata::presets {{class ""}} {
    variable presets
    if {$class eq ""} {return [dict keys $presets]}
    set out {}
    dict for {name spec} $presets {
        if {[lindex $spec 3 0 0] eq $class} {lappend out $name}
    }
    return $out
}

proc symbology::labdata::preset {name} {
    variable presets
    if {![dict exists $presets $name]} {error "no preset \"$name\""}
    lassign [dict get $presets $name] title ground zoom features
    set list {}
    foreach f $features {
        lassign $f class prim attrs
        lappend list [list $class $prim $attrs]
    }
    return [dict create title $title class [lindex $list 0 0] ground $ground \
        zoom $zoom features $list]
}

proc symbology::labdata::master {class} {
    variable masters
    expr {$class in $masters}
}

proc symbology::labdata::equipment {class} {
    variable equipments
    expr {$class in $equipments}
}

# The classes that go with CLASS at one place, the usual ones first.
proc symbology::labdata::related {class} {
    if {[string match BOY* $class] || [string match BCN* $class] || $class in {LITFLT LITVES}} {
        return {TOPMAR LIGHTS DAYMAR FOGSIG RTPBCN RETRFL RADRFL}
    }
    if {[master $class]} {return {LIGHTS FOGSIG RTPBCN DAYMAR RADRFL}}
    if {$class eq "LIGHTS"} {return {LIGHTS LNDMRK BCNSPP PILPNT FOGSIG}}
    if {[equipment $class]} {return {BOYLAT BCNLAT LNDMRK LIGHTS}}
    return {SOUNDG RESARE BOYSPP LIGHTS}
}
