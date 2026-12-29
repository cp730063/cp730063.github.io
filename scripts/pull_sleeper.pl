#!/usr/bin/perl
# Refresh one Sleeper league season -> data/raw/sleeper/<leagueId>/  (public API, no login)
#   perl scripts/pull_sleeper.pl <leagueId> [--players]
# --players also refreshes the NFL player catalog (several MB).
use strict; use warnings;
use FindBin qw($RealBin);
use JSON::PP;

my $LID = shift(@ARGV) // die "usage: pull_sleeper.pl <leagueId> [--players]\n";
$LID =~ /^\d+$/ or die "league id must be digits\n";
my $players = grep { $_ eq '--players' } @ARGV;

my $RAW = "$RealBin/../data/raw";
my $DIR = "$RAW/sleeper/$LID";
for ($RAW, "$RAW/sleeper", $DIR, "$DIR/matchups", "$DIR/transactions") { mkdir $_ unless -d }

# only replaces the saved file once a complete, parseable response has arrived
sub pull {
  my ($path, $file) = @_;
  my $tmp = "$file.tmp";
  system('curl','-sf','--compressed','--max-time','60','-o',$tmp,"https://api.sleeper.app/v1/$path") == 0
    or die "fetch failed: $path\n";
  open my $f,'<:raw',$tmp or die "open $tmp: $!"; local $/; my $body = <$f>; close $f;
  my $data = eval { JSON::PP->new->utf8->allow_nonref->decode($body) };
  die "bad response: $path\n" if $@;
  rename $tmp, $file or die "save $file: $!";
  return $data;
}

my $base = "league/$LID";
pull($base, "$DIR/league.json");
pull("$base/$_", "$DIR/$_.json") for qw(users rosters traded_picks winners_bracket losers_bracket);
for my $w (0..18) {
  pull("$base/matchups/$w", "$DIR/matchups/week_$w.json") if $w;
  pull("$base/transactions/$w", "$DIR/transactions/week_$w.json");
}
for my $d (@{ pull("$base/drafts", "$DIR/drafts.json") || [] }) {
  my $id = $d->{draft_id};
  pull("draft/$id/picks", "$DIR/draft_${id}_picks.json");
  pull("draft/$id/traded_picks", "$DIR/draft_${id}_traded_picks.json");
}
pull('players/nfl', "$RAW/sleeper_players_nfl.json") if $players;
print "sleeper $LID refreshed\n";
