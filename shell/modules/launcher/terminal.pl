# Runs a Terminal=true app in the default terminal and exits 0 only once the app's own program was executed.
#   launch DEADLINE_MS DIRECTORY COMMAND...  starts the terminal as a transient user service and waits for a receipt on a FIFO
#   exec FIFO COMMAND...  runs inside the terminal: execs COMMAND in a child, writes "S" once that exec succeeded or "E <errno>"
#   ended FIFO  the service's ExecStopPost: writes "U <SERVICE_RESULT> <EXIT_CODE> <EXIT_STATUS>"
use strict;
use warnings;
use Fcntl qw(O_RDWR O_WRONLY O_NONBLOCK);
use POSIX qw(mkfifo _exit);
use Time::HiRes qw(time);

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
    # Perl opens descriptors above $^F (2) close-on-exec: the child's exec closes this pipe, a failed exec writes errno to it.
    pipe(my $status_reader, my $status_writer) or die "terminal.pl: pipe: $!\n";
    my $child = fork // die "terminal.pl: fork: $!\n";
    if ($child == 0) {
        close $status_reader;
        exec { $command[0] } @command or do {
            syswrite($status_writer, "$!");
            _exit(127);
        };
    }
    close $status_writer;
    # Like a shell waiting for a foreground job: keyboard signals are the child's, termination requests are passed on.
    $SIG{INT} = $SIG{QUIT} = "IGNORE";
    $SIG{$_} = sub { kill $_[0] => $child } for qw(TERM HUP);
    my $error = "";
    while (1) {
        my $count = sysread($status_reader, my $chunk, 4096);
        if (!defined $count) {
            next if $!{EINTR};
            die "terminal.pl: read exec status: $!\n";
        }
        last if $count == 0;
        $error .= $chunk;
    }
    if ($error ne "") {
        syswrite($receipt, "E $error\n") if $receipt;
        waitpid($child, 0);
        die "terminal.pl: cannot execute $command[0]: $error\n";
    }
    syswrite($receipt, "S\n") if $receipt;
    close $receipt if $receipt;
    while (waitpid($child, 0) == -1) {
        die "terminal.pl: wait for $command[0]: $!\n" unless $!{EINTR};
    }
    my $signal = $? & 127;
    exit($? >> 8) unless $signal;
    $SIG{$_} = "DEFAULT" for qw(INT QUIT TERM HUP);
    kill $signal => $$;
    exit(128 + $signal);
}

if ($mode eq "ended") {
    my ($fifo) = @ARGV;
    my $receipt = receipt_writer($fifo) or exit 0;
    syswrite($receipt, join(" ", "U", map { $ENV{$_} // "-" } qw(SERVICE_RESULT EXIT_CODE EXIT_STATUS)) . "\n");
    exit 0;
}

die "terminal.pl: unknown mode $mode\n" unless $mode eq "launch";

my ($deadline_ms, $directory, @command) = @ARGV;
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

# Opened for reading and writing, the FIFO never reports end of file: only receipts and the deadline end the wait.
sysopen(my $receipt, $fifo, O_RDWR | O_NONBLOCK) or die "terminal.pl: open $fifo: $!\n";
my $deadline = time() + $deadline_ms / 1000;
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
    while ($received =~ s/\A([^\n]*)\n//) {
        my $line = $1;
        exit 0 if $line eq "S";
        die "terminal.pl: cannot execute $command[0]: $1\n" if $line =~ /\AE (.*)\z/;
        # A terminal client may hand the command to a server and exit successfully: then the helper's receipt is still to come.
        my ($result, $code, $status) = $line =~ /\AU (\S+) (\S+) (\S+)\z/ or die "terminal.pl: unexpected receipt '$line'\n";
        die "terminal.pl: the terminal ended before running $command[0] (result $result, $code $status)\n" if $result ne "success";
    }
    my $left = $deadline - time();
    die "terminal.pl: no receipt from the terminal within ${deadline_ms} ms\n" if $left <= 0;
    my $ready = "";
    vec($ready, fileno($receipt), 1) = 1;
    if (select($ready, undef, undef, $left) == -1) {
        next if $!{EINTR};
        die "terminal.pl: select on $fifo: $!\n";
    }
    my $count = sysread($receipt, my $chunk, 4096);
    if (!defined $count) {
        next if $!{EAGAIN} || $!{EINTR};
        die "terminal.pl: read $fifo: $!\n";
    }
    $received .= $chunk;
}
