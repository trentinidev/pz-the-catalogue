#!/usr/bin/perl
# The Catalogue -- rewrite a Blender FBX into the convention this mod's meshes share.
#
#     perl tools/fbx_normalize.pl in.fbx out.fbx [--spin-y DEGREES]
#     perl tools/fbx_normalize.pl --roundtrip some.fbx
#
# THE PROBLEM. A Blender FBX arrives in one of several shapes, and Project Zomboid draws
# them differently. The one this mod has already seen working in game is
# 42/media/models_X/ShopCatalogue.fbx, and it looks like this:
#
#     vertices    Y up, base of the object at Y = 0, centred on X and Z
#     Model node  no translation, no rotation, Lcl Scaling 2.54
#     file        UnitScaleFactor 1
#
# The artist's books arrived in exactly that shape. The parcels did not: Blender left the
# object's own rotation (-90 about X, its Z-up to FBX Y-up), a non-uniform scale and a
# translation on the Model node, with the raw vertices still a unit cube around the
# origin. Whether PZ applies a Model node's transform is a question nobody here can answer
# without a launch, and the two answers put the box in two different places -- one sunk
# halfway into the floor, the other floated off to the side.
#
# THE ANSWER IS TO MAKE THE QUESTION IRRELEVANT. Bake the node transform into the
# vertices, stand the result on Y = 0, centre it, and leave the node holding only the 2.54
# the known-good file holds. Then every mesh in the mod is in one convention, and whatever
# PZ does with the catalogue it already draws correctly, it does to these too.
#
# WHAT IT TOUCHES. Only the one Mesh model, its Geometry's Vertices, and its normals,
# tangents and binormals (rotated with the vertices; normals through the inverse of the
# scale, so a squashed box still lights correctly). UVs, materials, the texture
# reference, cameras and lights are copied through untouched. Nothing is reordered.
#
# --spin-y turns the baked mesh about the vertical axis before it is centred. It exists
# for the open book, whose spread runs along the opposite axis from vanilla's.
#
# --roundtrip parses a file and writes it straight back. The output has to be byte for
# byte the input, and the normalizer refuses to run on a file that fails it -- a writer
# that cannot reproduce an unmodified file is not one to trust with a modified one.

use strict;
use warnings;
use Compress::Zlib qw(uncompress);
use POSIX qw(floor);

my $NODE_SCALE = 2.54;
my $PI = 4 * atan2(1, 1);

# ------------------------------------------------------------------------------------
# Reading
# ------------------------------------------------------------------------------------

my ($d, $pos, $wide, $version);

sub load {
    my $path = shift;
    open my $fh, '<:raw', $path or die "$path: $!\n";
    local $/;
    $d = <$fh>;
    close $fh;
    substr($d, 0, 20) eq 'Kaydara FBX Binary  ' or die "$path: not a binary FBX\n";
    $version = unpack('V', substr($d, 23, 4));
    $wide = $version >= 7500;
    $pos = 27;
}

# Every property keeps its exact original bytes, so an untouched one is written back as
# it came. Only a property something below replaces is ever re-encoded.
sub read_prop {
    my $start = $pos;
    my $t = substr($d, $pos, 1); $pos++;
    my %size = (Y => 2, C => 1, I => 4, F => 4, D => 8, L => 8);
    if (exists $size{$t}) {
        $pos += $size{$t};
    } elsif ($t eq 'S' or $t eq 'R') {
        my $n = unpack('V', substr($d, $pos, 4)); $pos += 4 + $n;
    } elsif ($t =~ /^[fdlib]$/) {
        my (undef, undef, $clen) = unpack('VVV', substr($d, $pos, 12)); $pos += 12 + $clen;
    } else {
        die sprintf("unknown property type '%s' at %d\n", $t, $start);
    }
    return { type => $t, raw => substr($d, $start, $pos - $start) };
}

sub read_node {
    my ($end, $nprops, $plen);
    if ($wide) { ($end, $nprops, $plen) = unpack('Q<Q<Q<', substr($d, $pos, 24)); $pos += 24 }
    else       { ($end, $nprops, $plen) = unpack('VVV',    substr($d, $pos, 12)); $pos += 12 }
    my $nlen = unpack('C', substr($d, $pos, 1)); $pos += 1;
    return undef if $end == 0;
    my $name = substr($d, $pos, $nlen); $pos += $nlen;
    my @props = map { read_prop() } 1 .. $nprops;
    my @kids;
    my $null = 0;
    while ($pos < $end) {
        my $k = read_node();
        if (!$k) { $null = 1; last }
        push @kids, $k;
    }
    $pos = $end;
    return { name => $name, props => \@props, kids => \@kids, null => $null };
}

sub parse {
    my @top;
    while (1) {
        my $n = read_node();
        last unless $n;
        push @top, $n;
    }
    my $footer = substr($d, $pos);
    return (\@top, $footer);
}

# ------------------------------------------------------------------------------------
# Writing
# ------------------------------------------------------------------------------------

my $NULL_LEN;

sub node_bytes {
    my ($n, $at) = @_;
    my $props = join '', map { $_->{raw} } @{$n->{props}};
    my $head  = $wide ? 25 : 13;
    my $body_at = $at + $head + length($n->{name}) + length($props);
    my $kids = '';
    for my $k (@{$n->{kids}}) {
        $kids .= node_bytes($k, $body_at + length($kids));
    }
    $kids .= "\0" x $NULL_LEN if $n->{null};
    my $end = $body_at + length($kids);
    my $hdr = $wide
        ? pack('Q<Q<Q<C', $end, scalar @{$n->{props}}, length($props), length($n->{name}))
        : pack('VVVC',    $end, scalar @{$n->{props}}, length($props), length($n->{name}));
    return $hdr . $n->{name} . $props . $kids;
}

sub serialize {
    my ($top, $footer) = @_;
    $NULL_LEN = $wide ? 25 : 13;
    my $out = substr($d, 0, 27);
    for my $n (@$top) { $out .= node_bytes($n, length $out) }
    $out .= "\0" x $NULL_LEN;

    #   The footer pads to a 16-byte boundary measured from the file's start, so a body
    #   that changed length needs its padding recomputed. Its layout: a 16-byte id, four
    #   zero bytes, the alignment padding, the version, 120 zero bytes, a 16-byte magic.
    #   Everything but the padding is copied as it came.
    if (!$ENV{FBX_FORCE_FOOTER}
        && length($out) == length($d) - length($footer)
        && substr($d, 0, length $out) eq $out) {
        return $out . $footer;            # unchanged body: footer is already right
    }
    my $id   = substr($footer, 0, 16);
    my $tail = substr($footer, -(4 + 120 + 16));
    my $at   = length($out) + 16 + 4;
    my $pad  = (16 - ($at % 16)) % 16;
    $pad = 16 if $pad == 0;               # what Blender's writer emits on an exact fit
    #   Checked against all six Blender exports this mod has: forcing this path on an
    #   unmodified file reproduces every one byte for byte. Autodesk-written files (the
    #   vanilla meshes) pad by a different rule, which is why this only rewrites Blender
    #   output -- and why an unchanged body keeps its original footer above.
    return $out . $id . ("\0" x 4) . ("\0" x $pad) . $tail;
}

# ------------------------------------------------------------------------------------
# Helpers over the tree
# ------------------------------------------------------------------------------------

sub kid  { my ($n, $name) = @_; (grep { $_->{name} eq $name } @{$n->{kids}})[0] }
sub kids { my ($n, $name) = @_; grep { $_->{name} eq $name } @{$n->{kids}} }

sub prop_value {
    my $p = shift;
    my ($t, $raw) = ($p->{type}, substr($p->{raw}, 1));
    return unpack('d<', $raw) if $t eq 'D';
    return unpack('l<', $raw) if $t eq 'I';
    return unpack('q<', $raw) if $t eq 'L';
    return substr($raw, 4)    if $t eq 'S';
    if ($t eq 'd') {
        my ($len, $enc, $clen) = unpack('VVV', $raw);
        my $data = substr($raw, 12, $clen);
        $data = uncompress($data) if $enc == 1;
        return [ unpack("d<$len", $data) ];
    }
    die "prop_value: type $t not handled\n";
}

sub d_prop   { return { type => 'D', raw => 'D' . pack('d<', shift) } }
sub darr_prop {
    my $a = shift;
    return { type => 'd', raw => 'd' . pack('VVV', scalar @$a, 0, 8 * @$a) . pack('d<*', @$a) };
}

# The three doubles of a Properties70 entry, or undef if the file left it at default.
sub p70_get {
    my ($model, $key) = @_;
    my $pp = kid($model, 'Properties70') or return undef;
    for my $p (kids($pp, 'P')) {
        next unless prop_value($p->{props}[0]) eq $key;
        # Values start at the fifth property; a vector has three, UpAxis has one.
        return [ map { prop_value($p->{props}[$_]) } 4 .. $#{$p->{props}} ];
    }
    return undef;
}

sub p70_set {
    my ($model, $key, @v) = @_;
    my $pp = kid($model, 'Properties70') or die "Model has no Properties70\n";
    for my $p (kids($pp, 'P')) {
        next unless prop_value($p->{props}[0]) eq $key;
        $p->{props}[$_ + 4] = d_prop($v[$_]) for 0 .. 2;
        return;
    }
    #   Absent means default; add it in the same shape Blender writes, so a file that
    #   never moved its object still ends up saying what it is.
    my $s = sub { my $x = shift; { type => 'S', raw => 'S' . pack('V', length $x) . $x } };
    push @{$pp->{kids}}, {
        name => 'P', kids => [], null => 0,
        props => [ $s->($key), $s->($key), $s->(''), $s->('A'), map { d_prop($_) } @v ],
    };
}

# ------------------------------------------------------------------------------------
# The transform
# ------------------------------------------------------------------------------------

# FBX's default rotation order is XYZ: X is applied first, then Y, then Z.
sub rot_matrix {
    my ($rx, $ry, $rz) = map { $_ * $PI / 180 } @_;
    my ($cx, $sx, $cy, $sy, $cz, $sz) = (cos $rx, sin $rx, cos $ry, sin $ry, cos $rz, sin $rz);
    my @Rx = ([1,0,0],[0,$cx,-$sx],[0,$sx,$cx]);
    my @Ry = ([$cy,0,$sy],[0,1,0],[-$sy,0,$cy]);
    my @Rz = ([$cz,-$sz,0],[$sz,$cz,0],[0,0,1]);
    return mul(\@Rz, mul(\@Ry, \@Rx));
}

sub mul {
    my ($A, $B) = @_;
    my @C;
    for my $i (0..2) { for my $j (0..2) {
        $C[$i][$j] = 0;
        $C[$i][$j] += $A->[$i][$_] * $B->[$_][$j] for 0..2;
    } }
    return \@C;
}

sub apply { my ($M, @v) = @_; map { $M->[$_][0]*$v[0] + $M->[$_][1]*$v[1] + $M->[$_][2]*$v[2] } 0..2 }

sub normalize_mesh {
    my ($top, $spin) = @_;

    my ($gs)   = grep { $_->{name} eq 'GlobalSettings' } @$top;
    my ($objs) = grep { $_->{name} eq 'Objects' } @$top;
    die "no Objects node\n" unless $objs;

    my $up = p70_get($gs, 'UpAxis') // [1];
    die "UpAxis is not Y; this tool only writes the Y-up convention\n" unless $up->[0] == 1;

    my @meshes = grep { prop_value($_->{props}[2]) eq 'Mesh' } kids($objs, 'Model');
    my @geoms  = kids($objs, 'Geometry');
    die sprintf("expected one Mesh model and one Geometry, found %d and %d\n",
                scalar @meshes, scalar @geoms) unless @meshes == 1 && @geoms == 1;
    my ($model, $geom) = ($meshes[0], $geoms[0]);

    for my $k ('PreRotation', 'PostRotation', 'RotationPivot', 'ScalingPivot',
               'GeometricTranslation', 'GeometricRotation', 'GeometricScaling') {
        my $v = p70_get($model, $k) or next;
        my $def = $k eq 'GeometricScaling' ? 1 : 0;
        die "Model carries a non-default $k; not handled\n"
            if grep { abs($_ - $def) > 1e-9 } @$v;
    }

    my $T = p70_get($model, 'Lcl Translation') // [0, 0, 0];
    my $R = p70_get($model, 'Lcl Rotation')    // [0, 0, 0];
    my $S = p70_get($model, 'Lcl Scaling')     // [1, 1, 1];

    my $Rm    = rot_matrix(@$R);
    my $Spin  = rot_matrix(0, $spin, 0);
    my $Full  = mul($Spin, $Rm);

    # Vertices: S, then R, then T, then the extra spin. Translation is about to be thrown
    # away by the recentring, but it is applied anyway so the spin turns the object about
    # where it actually stood rather than about where its vertices happened to be stored.
    my $vn = kid($geom, 'Vertices') or die "Geometry has no Vertices\n";
    my @v = @{ prop_value($vn->{props}[0]) };
    my @out;
    for (my $i = 0; $i < @v; $i += 3) {
        my @p = ($v[$i] * $S->[0], $v[$i+1] * $S->[1], $v[$i+2] * $S->[2]);
        @p = apply($Rm, @p);
        $p[$_] += $T->[$_] for 0..2;
        @p = apply($Spin, @p);
        push @out, @p;
    }

    # Stand it on Y = 0 and centre it on X and Z.
    my (@mn, @mx);
    for (my $i = 0; $i < @out; $i += 3) {
        for my $a (0..2) {
            $mn[$a] = $out[$i+$a] if !defined $mn[$a] || $out[$i+$a] < $mn[$a];
            $mx[$a] = $out[$i+$a] if !defined $mx[$a] || $out[$i+$a] > $mx[$a];
        }
    }
    my @shift = (-($mn[0] + $mx[0]) / 2, -$mn[1], -($mn[2] + $mx[2]) / 2);
    for (my $i = 0; $i < @out; $i += 3) {
        $out[$i+$_] = ($out[$i+$_] + $shift[$_]) / $NODE_SCALE for 0..2;
    }
    $vn->{props}[0] = darr_prop(\@out);

    # Directions. Normals go through the INVERSE scale -- a box squashed in Y has normals
    # that lean towards Y, not away -- and every direction is renormalised afterwards.
    # Tangents and binormals are surface directions, so they take the scale as given.
    my @layers = (
        [ 'LayerElementNormal',   'Normals',   1 ],
        [ 'LayerElementTangent',  'Tangents',  0 ],
        [ 'LayerElementBinormal', 'Binormals', 0 ],
    );
    my $turned = 0;
    for my $l (@layers) {
        my ($layer, $field, $inverse) = @$l;
        for my $le (kids($geom, $layer)) {
            my $an = kid($le, $field) or next;
            my @n = @{ prop_value($an->{props}[0]) };
            for (my $i = 0; $i < @n; $i += 3) {
                my @p = map { $inverse ? $n[$i+$_] / $S->[$_] : $n[$i+$_] * $S->[$_] } 0..2;
                @p = apply($Full, @p);
                my $len = sqrt($p[0]**2 + $p[1]**2 + $p[2]**2) || 1;
                @n[$i .. $i+2] = map { $_ / $len } @p;
            }
            $an->{props}[0] = darr_prop(\@n);
            $turned++;
        }
    }

    p70_set($model, 'Lcl Translation', 0, 0, 0);
    p70_set($model, 'Lcl Rotation',    0, 0, 0);
    p70_set($model, 'Lcl Scaling',     $NODE_SCALE, $NODE_SCALE, $NODE_SCALE);

    return {
        verts => @out / 3, layers => $turned,
        size  => [ map { ($mx[$_] - $mn[$_]) / $NODE_SCALE } 0..2 ],
    };
}

# ------------------------------------------------------------------------------------

if (($ARGV[0] // '') eq '--roundtrip') {
    my $path = $ARGV[1] or die "usage: fbx_normalize.pl --roundtrip file.fbx\n";
    load($path);
    my ($top, $footer) = parse();
    my $again = serialize($top, $footer);
    if ($again eq $d) { print "roundtrip ok    $path\n"; exit 0 }
    my $i = 0; $i++ while $i < length($d) && substr($d,$i,1) eq substr($again,$i,1);
    printf "ROUNDTRIP FAIL  %s  (first difference at byte %d of %d / %d)\n",
           $path, $i, length $d, length $again;
    exit 1;
}

#   The texture paths an exporter writes are ABSOLUTE, and they are the artist's own disk:
#   drive letter, folder names, the name on the account. The game never reads them -- a
#   model block's `texture =` line is what PZ uses, which is why ShopCatalogue.fbx has
#   always worked with a path to somebody else's machine in it -- so in a public repo they
#   are nothing but a person's folder layout, published. Cut to the bare filename, which is
#   all a re-import into Blender needs to find the texture sitting beside the file.
#
#   EVERY string in the file, not a list of fields. Blender writes the same path in at
#   least five places -- Texture FileName, Video Filename (lower-case n), Video's Path
#   property, and the source .blend twice in the scene info -- and a list that names four
#   of them publishes the fifth. Anything that starts like a drive or a root is a path.
sub scrub_paths {
    my $top = shift;
    my $n = 0;
    my $walk;
    $walk = sub {
        my $node = shift;
        for my $i (0 .. $#{$node->{props}}) {
            my $p = $node->{props}[$i];
            next unless $p->{type} eq 'S';
            my $s = prop_value($p);
            next unless $s =~ m{^(?:[A-Za-z]:[\\/]|/|\\\\)};
            (my $base = $s) =~ s{.*[\\/]}{};
            $node->{props}[$i] = { type => 'S', raw => 'S' . pack('V', length $base) . $base };
            $n++;
        }
        $walk->($_) for @{$node->{kids}};
    };
    $walk->($_) for @$top;
    return $n;
}

my ($in, $out) = @ARGV[0, 1];
die "usage: fbx_normalize.pl in.fbx out.fbx [--spin-y DEGREES] [--paths-only]\n"
    unless $in && $out;
my $spin = 0;
my $pathsOnly = grep { $_ eq '--paths-only' } @ARGV;
for my $i (2 .. $#ARGV) { $spin = $ARGV[$i+1] if $ARGV[$i] eq '--spin-y' }

load($in);
my ($top, $footer) = parse();
die "$in: refusing -- it does not survive an unmodified round trip\n"
    unless serialize($top, $footer) eq $d;

#   --paths-only leaves the geometry byte for byte as the artist exported it. It is for a
#   mesh that is already in this mod's convention, where re-baking would change nothing but
#   the last bit of a few hundred doubles.
my $r = $pathsOnly ? undef : normalize_mesh($top, $spin);
my $scrubbed = scrub_paths($top);
my $bytes = serialize($top, $footer);

open my $fh, '>:raw', $out or die "$out: $!\n";
print $fh $bytes;
close $fh;

printf "%s -> %s\n", $in, $out;
printf "  %d verts, %d direction layer(s) turned, spin %g\n" .
       "  raw size  X %.4f  Y %.4f  Z %.4f   (node scale %.2f, base at Y = 0)\n",
       $r->{verts}, $r->{layers}, $spin, @{$r->{size}}, $NODE_SCALE if $r;
printf "  geometry untouched\n" unless $r;
printf "  %d absolute texture path(s) cut to a filename\n", $scrubbed;
