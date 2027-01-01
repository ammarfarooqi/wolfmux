#!/usr/bin/perl
# map-git.pl <folder>: runs one git command for lib/map-git.sh. The tmux server starts it, so the program of a hook or a
# filter that git starts is a child of that server and not of the Mac app.
#
# <folder>/ask holds, each ended by a NUL: the seconds it may take, the directory, the number of words, the words, and
# the whole environment. The files out, err and code are there already. Into code goes git's exit code, or "late".
use strict;
use warnings;
use Fcntl;
use POSIX ();

use constant GRACE => 5;    # seconds between asking git to stop and ending it

chdir($ARGV[0] // '') or exit 1;

sub target {
    sysopen(my $file, $_[0], O_WRONLY | O_NOFOLLOW) or exit 1;
    return $file;
}

open(my $asked, '<', 'ask') or exit 1;
my @parts = split(/\0/, do { local $/; <$asked> } // '', -1);
pop @parts;
my ($limit, $directory, $count) = splice(@parts, 0, 3);
my @words = splice(@parts, 0, $count);
my %environment = map { split(/=/, $_, 2) } @parts;
my ($out, $err, $code) = map { target($_) } qw(out err code);

my $git = fork() // exit 1;
if (!$git) {
    POSIX::setsid();        # a group of its own, so the limit ends what a hook started too
    open(STDIN, '<', '/dev/null') && open(STDOUT, '>&', $out) && open(STDERR, '>&', $err) && chdir($directory)
        or POSIX::_exit(126);
    %ENV = %environment;
    { no warnings 'exec'; exec { $words[0] } @words; }
    POSIX::_exit(127);
}

# Waits for git for at most so many seconds: 1 when it has ended.
sub ended {
    my ($seconds) = @_;
    my $done = eval {
        local $SIG{ALRM} = sub { die "late\n" };
        alarm $seconds;
        waitpid($git, 0);
        alarm 0;
        1;
    };
    return $done;
}

my $word;
if (ended($limit)) {
    $word = $? & 127 ? 128 + ($? & 127) : $? >> 8;
} else {
    $word = 'late';
    kill 'TERM', -$git;
    my $gone = ended(GRACE);
    kill 'KILL', -$git;
    waitpid($git, 0) if !$gone;
}
syswrite($code, "$word\n");
