#!/usr/bin/perl
# The Catalogue -- what is actually inside a binary FBX.
#
#     perl tools/fbx_inspect.pl some.fbx
#
# WHY THIS EXISTS. tools/fbx_bbox.ps1 answers one question -- how big is the first vertex
# array -- and that question is not enough. An FBX is a tree: it can hold several meshes,
# each Model node carries its own translation, rotation and scale on top of the raw
# vertices, and GlobalSettings says which way is up and how big a unit is. A box whose
# vertices span 2 units can render at a quarter of that if Blender left an unapplied 0.25
# object scale on it, and a pallet can be four separate meshes of which the bbox tool
# sees one. Both of those are wrong-size bugs that cannot be seen from the vertices alone,
# and wrong size is exactly what has already cost this mod a round of meshes.
#
# So this walks the whole tree and reports, per file:
#   - GlobalSettings: UpAxis, FrontAxis, CoordAxis (with signs), UnitScaleFactor
#   - every Geometry: name, vertex count, and its own bounding box
#   - every Model: name, type, Lcl Translation / Rotation / Scaling (non-default only)
#   - every Texture/Video filename the file references
#
# Read-only. Pure Perl, no modules beyond the core zlib binding, which is what the
# compressed arrays need.

use strict;
use warnings;
use Compress::Zlib qw(uncompress);

my $path = shift or die "usage: fbx_inspect.pl <file.fbx>\n";
open my $fh, '<:raw', $path or die "$path: $!\n";
local $/;
my $d = <$fh>;
close $fh;

substr($d, 0, 20) eq 'Kaydara FBX Binary  ' or die "$path: not a binary FBX\n";
my $version = unpack('V', substr($d, 23, 4));
my $wide = $version >= 7500;          # 64-bit record headers from 7.5 on

my $pos = 27;

sub read_prop {
    my $t = substr($d, $pos, 1); $pos++;
    if    ($t eq 'Y') { my $v = unpack('s<', substr($d,$pos,2)); $pos += 2; return $v }
    elsif ($t eq 'C') { my $v = unpack('C',  substr($d,$pos,1)); $pos += 1; return $v }
    elsif ($t eq 'I') { my $v = unpack('l<', substr($d,$pos,4)); $pos += 4; return $v }
    elsif ($t eq 'F') { my $v = unpack('f<', substr($d,$pos,4)); $pos += 4; return $v }
    elsif ($t eq 'D') { my $v = unpack('d<', substr($d,$pos,8)); $pos += 8; return $v }
    elsif ($t eq 'L') { my $v = unpack('q<', substr($d,$pos,8)); $pos += 8; return $v }
    elsif ($t eq 'S' or $t eq 'R') {
        my $n = unpack('V', substr($d,$pos,4)); $pos += 4;
        my $v = substr($d,$pos,$n); $pos += $n; return $v;
    }
    elsif ($t =~ /^[fdlib]$/) {
        my ($len, $enc, $clen) = unpack('VVV', substr($d,$pos,12)); $pos += 12;
        my $raw = substr($d,$pos,$clen); $pos += $clen;
        $raw = uncompress($raw) if $enc == 1;
        die "bad array\n" unless defined $raw;
        my %fmt = (f => 'f<', d => 'd<', l => 'q<', i => 'l<', b => 'C');
        return [ unpack("$fmt{$t}$len", $raw) ];
    }
    die sprintf("unknown property type '%s' at %d\n", $t, $pos - 1);
}

sub read_node {
    my ($end, $nprops, $plen, $nlen);
    if ($wide) {
        ($end, $nprops, $plen) = unpack('Q<Q<Q<', substr($d,$pos,24)); $pos += 24;
    } else {
        ($end, $nprops, $plen) = unpack('VVV', substr($d,$pos,12)); $pos += 12;
    }
    $nlen = unpack('C', substr($d,$pos,1)); $pos += 1;
    return undef if $end == 0;                        # the null record
    my $name = substr($d,$pos,$nlen); $pos += $nlen;
    my @props = map { read_prop() } 1 .. $nprops;
    my @kids;
    while ($pos < $end) {
        my $k = read_node();
        last unless $k;
        push @kids, $k;
    }
    $pos = $end;
    return { name => $name, props => \@props, kids => \@kids };
}

my @top;
while ($pos < length($d) - 160) {
    my $n = read_node();
    last unless $n;
    push @top, $n;
}

sub kid  { my ($n, $name) = @_; return (grep { $_->{name} eq $name } @{$n->{kids}})[0] }
sub kids { my ($n, $name) = @_; return grep { $_->{name} eq $name } @{$n->{kids}} }

sub p70 {
    my ($n) = @_;
    my %p;
    my $pp = kid($n, 'Properties70') or return \%p;
    for my $p (kids($pp, 'P')) {
        my @v = @{$p->{props}};
        $p{$v[0]} = [ @v[4 .. $#v] ];
    }
    return \%p;
}

sub clean { my $s = shift; $s =~ s/\x00\x01.*//s; return $s }

printf "%s  (FBX %d)\n", $path, $version;

my ($gs) = grep { $_->{name} eq 'GlobalSettings' } @top;
if ($gs) {
    my $p = p70($gs);
    my @axis = qw(X Y Z);
    for my $k (qw(UpAxis FrontAxis CoordAxis)) {
        next unless $p->{$k};
        my $sign = $p->{"${k}Sign"} ? ($p->{"${k}Sign"}[0] < 0 ? '-' : '+') : '+';
        printf "  %-16s %s%s\n", $k, $sign, $axis[$p->{$k}[0]];
    }
    printf "  %-16s %s\n", 'UnitScaleFactor', $p->{UnitScaleFactor}[0] if $p->{UnitScaleFactor};
}

my ($objs) = grep { $_->{name} eq 'Objects' } @top;
die "no Objects node\n" unless $objs;

for my $g (kids($objs, 'Geometry')) {
    my $vn = kid($g, 'Vertices') or next;
    my @v = @{ $vn->{props}[0] };
    my (@mn, @mx);
    for (my $i = 0; $i < @v; $i += 3) {
        for my $a (0 .. 2) {
            $mn[$a] = $v[$i+$a] if !defined $mn[$a] || $v[$i+$a] < $mn[$a];
            $mx[$a] = $v[$i+$a] if !defined $mx[$a] || $v[$i+$a] > $mx[$a];
        }
    }
    printf "  Geometry %-22s %4d verts   X %8.4f..%8.4f  Y %8.4f..%8.4f  Z %8.4f..%8.4f\n",
        clean($g->{props}[1]), @v / 3, $mn[0], $mx[0], $mn[1], $mx[1], $mn[2], $mx[2];
}

for my $m (kids($objs, 'Model')) {
    my $p = p70($m);
    my @bits;
    for my $k ('Lcl Translation', 'Lcl Rotation', 'Lcl Scaling', 'PreRotation', 'GeometricTranslation') {
        next unless $p->{$k};
        my @x = @{$p->{$k}};
        my $default = ($k eq 'Lcl Scaling') ? 1 : 0;
        next unless grep { abs($_ - $default) > 1e-6 } @x;
        push @bits, sprintf("%s(%.4f %.4f %.4f)", $k, @x);
    }
    printf "  Model    %-22s %-8s %s\n", clean($m->{props}[1]), $m->{props}[2],
        @bits ? join('  ', @bits) : '(identity)';
}

for my $t (kids($objs, 'Texture'), kids($objs, 'Video')) {
    for my $k ('FileName', 'RelativeFilename') {
        my $f = kid($t, $k) or next;
        printf "  %-8s %-16s %s\n", $t->{name}, $k, $f->{props}[0];
    }
}
