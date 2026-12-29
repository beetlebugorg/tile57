#!/usr/bin/env tclsh
# Makes vendor/s101/catalogue.json and vendor/s101/permitted.json from the S-101
# Feature Catalogue of the IHO. Nobody edits the two files by hand.
#
#     tclsh tools/feature-catalogue.tcl CATALOGUE.xml vendor/s101
#
# The edition of the catalogue must be the edition of the drawing rules.
# vendor/s101/README.md says which one is there now.

# The document as a tree. A node is a list: name, attributes, text, children.
# The catalogue has no CDATA section and no comment inside an element.
proc parse {xml} {
    regsub -all {<!--.*?-->} $xml {} xml
    set stack [list [list {} {} {} {}]]
    foreach {all close name attributes empty text} \
            [regexp -all -inline {<(/?)([\w:.-]+)([^<>]*?)(/?)>([^<]*)} $xml] {
        regsub {^.*:} $name {} name
        if {$close ne ""} {
            set node [lindex $stack end]
            set stack [lrange $stack 0 end-1]
            if {[lindex $node 0] ne $name} {error "the element $name closes [lindex $node 0]"}
            lset stack end 3 [linsert [lindex $stack end 3] end $node]
            continue
        }
        set list {}
        foreach {- key value} [regexp -all -inline {([\w:.-]+)="([^"]*)"} $attributes] {
            dict set list [regsub {^.*:} $key {}] $value
        }
        set node [list $name $list [string map {&amp; & &lt; < &gt; > &quot; \"} [string trim $text]] {}]
        if {$empty ne ""} {
            lset stack end 3 [linsert [lindex $stack end 3] end $node]
        } else {
            lappend stack $node
        }
    }
    return [lindex $stack 0]
}

proc children {node name} {
    lmap child [lindex $node 3] {
        if {[lindex $child 0] ne $name} continue
        set child
    }
}

# The text of the first child NAME of NODE, or the empty string.
proc text {node name} {
    lindex [children $node $name] 0 2
}

proc quote {text} {
    return "\"[string map {\\ \\\\ \" \\\"} $text]\""
}

proc quotes {texts} {
    return "\[[join [lmap text $texts {quote $text}] ,]\]"
}

proc codes {node name} {
    lmap child [children $node $name] {lindex $child 2}
}

proc references {node name} {
    lmap child [children $node $name] {dict get [lindex $child 1] ref}
}

# The attributes of a class or of a complex attribute: the code, and the lowest and
# the highest count of its values. -1 is no limit.
proc bindings {node name} {
    set out {}
    foreach binding [children $node $name] {
        set count [lindex [children $binding multiplicity] 0]
        set upper [text $count upper]
        if {$upper eq ""} {set upper -1}
        lappend out "\[[quote [lindex [references $binding attribute] 0]],[text $count lower],$upper\]"
    }
    return "\[[join $out ,]\]"
}

proc object {pairs} {
    return "{[join [lmap {key value} $pairs {string cat [quote $key] : $value}] ,]}"
}

# All elements NAME in the group GROUP.
proc entries {root group name} {
    set out {}
    foreach node [children $root $group] {lappend out {*}[children $node $name]}
    return $out
}

proc catalogue {root} {
    set roles {}
    foreach node [entries $root S100_FC_Roles S100_FC_Role] {
        lappend roles [text $node code] [object [list name [quote [text $node name]]]]
    }
    foreach {group element list} {
        S100_FC_FeatureAssociations S100_FC_FeatureAssociation features
        S100_FC_InformationAssociations S100_FC_InformationAssociation informations
    } {
        set $list {}
        foreach node [entries $root $group $element] {
            lappend $list [text $node code] [object [list name [quote [text $node name]] \
                roles [quotes [references $node role]]]]
        }
    }
    set simple {}
    foreach node [entries $root S100_FC_SimpleAttributes S100_FC_SimpleAttribute] {
        lappend simple [text $node code] [object [list \
            valueType [quote [text $node valueType]] alias [quotes [codes $node alias]]]]
    }
    set complex {}
    foreach node [entries $root S100_FC_ComplexAttributes S100_FC_ComplexAttribute] {
        lappend complex [text $node code] [object [list \
            bindings [bindings $node subAttributeBinding] alias [quotes [codes $node alias]]]]
    }
    set classes {}
    foreach node [entries $root S100_FC_FeatureTypes S100_FC_FeatureType] {
        lappend classes [text $node code] [object [list alias [quotes [codes $node alias]] \
            primitives [quotes [codes $node permittedPrimitives]] \
            bindings [bindings $node attributeBinding]]]
    }
    set information {}
    foreach node [entries $root S100_FC_InformationTypes S100_FC_InformationType] {
        lappend information [text $node code] [object [list bindings [bindings $node attributeBinding]]]
    }
    return [object [list roles [object $roles] featureAssociations [object $features] \
        informationAssociations [object $informations] simpleAttrs [object $simple] \
        complexAttrs [object $complex] featureTypes [object $classes] \
        informationTypes [object $information]]]
}

# The values that a class permits for an attribute, where the class has a list.
proc permitted {root} {
    set classes {}
    foreach node [entries $root S100_FC_FeatureTypes S100_FC_FeatureType] {
        set lists {}
        foreach binding [children $node attributeBinding] {
            set values {}
            foreach group [children $binding permittedValues] {lappend values {*}[codes $group value]}
            if {$values eq ""} continue
            dict set lists [lindex [references $binding attribute] 0] "\[[join $values ,]\]"
        }
        if {$lists ne ""} {dict set classes [text $node code] [object [lsort -stride 2 $lists]]}
    }
    set lines [lmap {class lists} [lsort -stride 2 $classes] {string cat "  " [quote $class] ": " $lists}]
    return "{\n[join $lines ,\n]\n}\n"
}

proc main {file folder} {
    set channel [open $file]
    chan configure $channel -encoding utf-8
    set root [lindex [children [parse [read $channel]] S100_FC_FeatureCatalogue] 0]
    close $channel
    if {$root eq ""} {error "$file is not a feature catalogue"}
    foreach {name text} [list catalogue.json [catalogue $root] permitted.json [permitted $root]] {
        set channel [open [file join $folder $name] w]
        chan configure $channel -encoding utf-8 -translation lf
        puts -nonewline $channel $text
        close $channel
    }
    puts "S-101 Feature Catalogue [text $root versionNumber] of [text $root versionDate]"
}

if {[llength $argv] != 2} {
    puts stderr "usage: tclsh tools/feature-catalogue.tcl CATALOGUE.xml FOLDER"
    exit 2
}
main {*}$argv
