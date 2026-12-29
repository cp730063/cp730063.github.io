#!/usr/bin/perl
# Downloads fresh data for every league and rebuilds the site.
# Run daily by .github/workflows/update-leagues.yml; also works locally:
#   perl scripts/update_all.pl
# ESPN login comes from ESPN_SWID / ESPN_S2, or the local creds file.
use strict; use warnings; use JSON::PP;
use FindBin qw($RealBin);
my $ROOT = "$RealBin/..";
chdir $ROOT or die "chdir $ROOT: $!";
my $J = JSON::PP->new->utf8->canonical;
my @now = gmtime();
my ($year, $month) = ($now[5] + 1900, $now[4] + 1);

sub slurp { local $/; open my $f, '<:raw', $_[0] or die "open $_[0]: $!"; my $c = <$f>; close $f; $c }
sub run   { system($^X, @_) == 0 or die "FAILED: @_\n" }
sub try   { system($^X, @_) == 0 }

my %sleeper;
for my $cfgfile (glob('scripts/leagues/*.json')) {
  my $cfg = $J->decode(slurp($cfgfile));
  $sleeper{$_} = 1 for values %{ $cfg->{sleeper} || {} };
  my $lid = $cfg->{espnId} or next;
  my $mlb = ($cfg->{sport} || 'nfl') eq 'mlb';
  my $game = $mlb ? 'flb' : 'ffl';
  my ($first, $last) = @{ $cfg->{espnYears} };
  run('scripts/pull_espn_history.pl', $game, $lid, $first, $last);

  # a football season runs Aug-Jan under its starting year; baseball Mar-Oct
  my $season  = $month >= ($mlb ? 3 : 8) ? $year : $year - 1;
  my $playing = $mlb ? ($month >= 3 && $month <= 10) : ($month >= 8 || $month == 1);

  # a renewed ESPN league rolls over by itself (dynasty moved to Sleeper, so it stays put)
  if ($season == $last + 1 && !%{ $cfg->{sleeper} || {} }
      && try('scripts/pull_espn_history.pl', $game, $lid, $season, $season)) {
    my $text = slurp($cfgfile);
    $text =~ s/("espnYears"\s*:\s*\[\s*\d+\s*,\s*)\d+/$1$season/ or die "cannot roll $cfgfile\n";
    open my $o, '>:raw', $cfgfile or die; print $o $text; close $o;
    $last = $season;
  }

  if ($mlb) {
    for my $y ($first .. $last) {
      next if -e "data/raw/espn/$lid/pool/$y.json" && !($playing && $y == $season);
      try('scripts/pull_espn_pool.pl', $lid, $y, $y) or warn "no player pool for $y\n";
    }
  } elsif ($playing && $season >= $first && $season <= $last) {
    run('scripts/pull_espn_player_weeks.pl', $lid, $season, $season);
  }
}

my $catalog = 1;
for my $lid (sort keys %sleeper) {
  run('scripts/pull_sleeper.pl', $lid, $catalog ? '--players' : ());
  $catalog = 0;
}

run('scripts/build_all.pl');
run('scripts/build_index.pl');
try('scripts/pull_values.pl') or warn "trade values not refreshed\n";

# ---------------------------------------------------------------------------
# Safety net: never let a bad download rewrite history that is already published.
sub published { my $c = `git show HEAD:$_[0]`; $? == 0 ? $J->decode($c) : undef }
my @problems;
for my $file (glob('bundles/*.json')) {
  next if $file =~ /\.(?:values|lineups)\.json$/ || $file =~ /(?:leagues|research)\.json$/;
  my $old = published($file) or next;
  my $new = $J->decode(slurp($file));
  my %new = map { $_->{year} => $_ } @{ $new->{seasons} };
  my $latest = (sort { $a <=> $b } map { $_->{year} } @{ $old->{seasons} })[-1];
  for my $s (@{ $old->{seasons} }) {
    my $n = $new{ $s->{year} };
    if (!$n) { push @problems, "$file: season $s->{year} disappeared"; next; }
    next unless $s->{champion} || $s->{year} < $latest;
    my $line = sub {
      join ';', ($_[0]{champion} // ''),
        sort map { "$_->{personId}=$_->{w}-$_->{l}-$_->{t}" } @{ $_[0]{entries} };
    };
    push @problems, "$file: $s->{year} results changed" if $line->($s) ne $line->($n);
  }
  for my $key (qw(playerSeasons drafts)) {
    my ($was, $is) = map { scalar @{ $_->{$key} || [] } } $old, $new;
    push @problems, "$file: $key fell from $was to $is" if $is < 0.98 * $was;
  }
}
die "NOT publishing:\n  " . join("\n  ", @problems) . "\n" if @problems;

# On GitHub, throw away rebuilds where only the timestamps moved.
if ($ENV{GITHUB_ACTIONS}) {
  my $strip = sub {
    my ($d) = @_;
    delete @$d{qw(generated_at generated)} if ref $d eq 'HASH';
    $J->encode($d);
  };
  my $changed = 0;
  for my $file (split /\n/, `git diff --name-only -- bundles`) {
    my $old = published($file);
    $changed++ if !$old || $strip->($old) ne $strip->($J->decode(slurp($file)));
  }
  $changed++ if `git ls-files --others --exclude-standard -- bundles`;
  system('git', 'checkout', '--', 'bundles', 'index.html') unless $changed;
}
print "update complete\n";
