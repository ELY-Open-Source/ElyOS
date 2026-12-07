# Runs a Terminal=true app in the default terminal and exits 0 only once the app's own program was executed.
#   launch DIRECTORY COMMAND...  starts the terminal as a transient user service and waits for the receipt on a FIFO
#   exec FIFO COMMAND...         runs inside the terminal: writes "S", then execs COMMAND; on failure writes "E <errno>"
#   ended FIFO                   the service's ExecStopPost: writes "U", so a terminal that never ran COMMAND ends the wait
use strict;
use warnings;
use Fcntl qw(O_RDONLY O_WRONLY O_NONBLOCK);
use POSIX qw(mkfifo);

my $mode = shift @ARGV // die "terminal.pl: no mode given\n";

# The FIFO's write end, or nothing when no launcher is reading it any more.
sub receipt_writer {
    my ($fifo) = @_;
    sysopen(my $writer, $fifo, O_WRONLY | O_NONBLOCK) or return;
    return $writer;
}

if ($mode eq "exec") {
    my ($fifo, @command) = @ARGV;
    die "terminal.pl: no command given\n" unless @command;
    my $receipt = receipt_writer($fifo);
    warn "terminal.pl: nothing reads $fifo ($!), running $command[0] without a receipt\n" unless $receipt;
    syswrite($receipt, "S\n") if $receipt;
    # Perl opens descriptors above $^F (2) close-on-exec, so a successful exec closes the receipt without writing to it.
    exec { $command[0] } @command or do {
        my $error = "$!";
        syswrite($receipt, "E $error\n") if $receipt;
        die "terminal.pl: cannot execute $command[0]: $error\n";
    };
}

if ($mode eq "ended") {
    my ($fifo) = @ARGV;
    my $receipt = receipt_writer($fifo) or exit 0;
    syswrite($receipt, "U\n");
    exit 0;
}

die "terminal.pl: unknown mode $mode\n" unless $mode eq "launch";

my ($directory, @command) = @ARGV;
die "terminal.pl: no command given\n" unless @command;
my $runtime = $ENV{XDG_RUNTIME_DIR} or die "terminal.pl: XDG_RUNTIME_DIR is not set\n";
my $fifo = sprintf("%s/ely-launcher-receipt-%d-%08x", $runtime, $$, int(rand(0xffffffff)));
# systemd parses ExecStopPost= itself: its words must need no quoting and contain no % specifiers.
for my $word ($^X, $0, $fifo) {
    die "terminal.pl: $word cannot be passed in ExecStopPost=\n" unless $word =~ m{\A[\w./+-]+\z};
}
mkfifo($fifo, 0600) or die "terminal.pl: mkfifo $fifo: $!\n";
END { unlink $fifo if defined $fifo && -p $fifo }
$SIG{$_} = sub { exit 1 } for qw(INT TERM HUP);

sysopen(my $receipt, $fifo, O_RDONLY | O_NONBLOCK) or die "terminal.pl: open $fifo: $!\n";
my @run = (
    "systemd-run", "--user", "--collect", "--quiet", "--service-type=exec", "--expand-environment=no",
    "--property=ExecStopPost=-:$^X $0 ended $fifo",
    ($directory eq "" ? () : ("--working-directory=$directory")),
    "--", "xdg-terminal-exec", "--", $^X, $0, "exec", $fifo, @command,
);
system { $run[0] } @run;
die "terminal.pl: systemd-run could not be started: $!\n" if $? == -1;
die "terminal.pl: systemd-run exited with " . ($? >> 8) . "\n" if $? != 0;

my $received = "";
while (1) {
    my $ready = "";
    vec($ready, fileno($receipt), 1) = 1;
    # On Linux a FIFO read end is not ready until a writer opened since it sends data or hangs up.
    if (select($ready, undef, undef, undef) == -1) {
        next if $!{EINTR};
        die "terminal.pl: select on $fifo: $!\n";
    }
    my $count = sysread($receipt, my $chunk, 4096);
    if (!defined $count) {
        next if $!{EAGAIN} || $!{EINTR};
        die "terminal.pl: read $fifo: $!\n";
    }
    last if $count == 0;
    $received .= $chunk;
}
die "terminal.pl: cannot execute $command[0]: $1\n" if $received =~ /^E (.*)$/m;
exit 0 if $received =~ /^S$/m;
die "terminal.pl: the terminal ended before running $command[0]\n";
