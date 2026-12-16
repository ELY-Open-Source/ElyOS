# Runs a Terminal=true app in the default terminal and exits 0 only once the app's own program was executed.
#   launch DEADLINE_MS UNIT DIRECTORY COMMAND...  starts the terminal as the transient user service UNIT (named by systemd when empty) and waits for a receipt on a FIFO
#   exec DEADLINE FIFO COMMAND...  runs inside the terminal: execs COMMAND in a child, writes "S" once that exec succeeded or "E <reason>"
#   ended FIFO  the service's ExecStopPost: writes "U <SERVICE_RESULT> <EXIT_CODE> <EXIT_STATUS>"
# DEADLINE is an absolute CLOCK_MONOTONIC time in seconds; a request past it is void and its command is not run.
use strict;
use warnings;
use Fcntl qw(F_SETFD O_RDWR O_WRONLY O_NONBLOCK);
use POSIX qw(mkfifo _exit);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);

# The exec child's process name from its fork until its exec replaces it; a child that still has it has not executed its command.
my $before_exec = "ely-pre-exec";

my $mode = shift @ARGV // die "terminal.pl: no mode given\n";

sub now { return clock_gettime(CLOCK_MONOTONIC) }

# Sets this process's name (comm), which a fork inherits and an exec replaces; returns the previous one.
sub rename_process {
    my ($name) = @_;
    open(my $reader, "<", "/proc/self/comm") or die "terminal.pl: open /proc/self/comm: $!\n";
    chomp(my $previous = <$reader> // die "terminal.pl: read /proc/self/comm: $!\n");
    open(my $writer, ">", "/proc/self/comm") or die "terminal.pl: open /proc/self/comm: $!\n";
    print $writer $name or die "terminal.pl: write /proc/self/comm: $!\n";
    close $writer or die "terminal.pl: rename to $name: $!\n";
    return $previous;
}

# The FIFO's write end, or nothing when no launcher is reading it any more.
sub receipt_writer {
    my ($fifo) = @_;
    sysopen(my $writer, $fifo, O_WRONLY | O_NONBLOCK) or return;
    return $writer;
}

# True once $handle is readable, false when the deadline passes first.
sub readable_by {
    my ($handle, $deadline) = @_;
    while (1) {
        my $left = $deadline - now();
        return 0 if $left <= 0;
        my $ready = "";
        vec($ready, fileno($handle), 1) = 1;
        my $found = select($ready, undef, undef, $left);
        return 1 if $found > 0;
        die "terminal.pl: select: $!\n" if $found == -1 && !$!{EINTR};
    }
}

if ($mode eq "exec") {
    my ($deadline, $fifo, @command) = @ARGV;
    die "terminal.pl: no command given\n" unless @command;
    my $receipt = receipt_writer($fifo) or die "terminal.pl: nothing reads $fifo ($!), not running $command[0]\n";
    # Perl opens descriptors above $^F (2) close-on-exec: the child's exec closes this pipe, a child that does not exec writes why.
    pipe(my $status_reader, my $status_writer) or die "terminal.pl: pipe: $!\n";
    my $name = rename_process($before_exec);
    my $child = fork // die "terminal.pl: fork: $!\n";
    if ($child == 0) {
        close $status_reader;
        my $reason;
        if (!receipt_writer($fifo)) {
            $reason = "nothing reads the receipt FIFO any more ($!)";
        } elsif (now() >= $deadline) {
            $reason = "the launch deadline has passed";
        } else {
            exec { $command[0] } @command or $reason = "$!";
        }
        syswrite($status_writer, $reason);
        _exit(127);
    }
    rename_process($name);
    close $status_writer;
    # Like a shell waiting for a foreground job: keyboard signals are the child's, termination requests are passed on.
    $SIG{INT} = $SIG{QUIT} = "IGNORE";
    $SIG{PIPE} = "IGNORE";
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
    # End of file alone also follows a child that died before its exec. The kernel closes the pipe before it renames the process, so wait for the new name or for death.
    while ($error eq "") {
        open(my $stat, "<", "/proc/$child/stat") or do { $error = "cannot read /proc/$child/stat: $!"; last };
        my $line = <$stat> // "";
        my ($name, $state) = $line =~ /\A\d+ \((.*)\) (\S)/s or do { $error = "unexpected /proc/$child/stat '$line'"; last };
        last if $name ne $before_exec;
        $error = "the child ended before executing it" if $state eq "Z";
        $error = "it was not executed by the launch deadline" if $error eq "" && now() >= $deadline;
    }
    if ($error ne "") {
        syswrite($receipt, "E $error\n");
        waitpid($child, 0);
        die "terminal.pl: not running $command[0]: $error\n";
    }
    syswrite($receipt, "S\n");
    close $receipt;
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

my ($deadline_ms, $unit, $directory, @command) = @ARGV;
die "terminal.pl: no command given\n" unless @command;
my $deadline = now() + $deadline_ms / 1000;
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
my @run = (
    "systemd-run", "--user", "--collect", "--quiet", "--service-type=exec", "--expand-environment=no",
    ($unit eq "" ? () : ("--unit=$unit")),
    "--property=ExecStopPost=-:$^X $0 ended $fifo",
    ($directory eq "" ? () : ("--working-directory=$directory")),
    "--", "xdg-terminal-exec", "--", $^X, $0, "exec", sprintf("%.6f", $deadline), $fifo, @command,
);
# systemd-run holds this pipe's write end until it exits, so its end of file is waited for under the same deadline.
pipe(my $run_reader, my $run_writer) or die "terminal.pl: pipe: $!\n";
fcntl($run_writer, F_SETFD, 0) or die "terminal.pl: fcntl: $!\n";
my $runner = fork // die "terminal.pl: fork: $!\n";
if ($runner == 0) {
    close $run_reader;
    exec { $run[0] } @run or print STDERR "terminal.pl: systemd-run could not be started: $!\n";
    _exit(127);
}
close $run_writer;
if (!readable_by($run_reader, $deadline)) {
    kill KILL => $runner;
    waitpid($runner, 0);
    die "terminal.pl: systemd-run did not finish within ${deadline_ms} ms\n";
}
waitpid($runner, 0);
die "terminal.pl: systemd-run exited with " . ($? >> 8) . "\n" if $? != 0;

my $received = "";
while (1) {
    while ($received =~ s/\A([^\n]*)\n//) {
        my $line = $1;
        exit 0 if $line eq "S";
        die "terminal.pl: $command[0] was not run: $1\n" if $line =~ /\AE (.*)\z/;
        # A terminal client may hand the command to a server and exit successfully: then the helper's receipt is still to come.
        my ($result, $code, $status) = $line =~ /\AU (\S+) (\S+) (\S+)\z/ or die "terminal.pl: unexpected receipt '$line'\n";
        die "terminal.pl: the terminal ended before running $command[0] (result $result, $code $status)\n" if $result ne "success";
    }
    die "terminal.pl: no receipt from the terminal within ${deadline_ms} ms\n" unless readable_by($receipt, $deadline);
    my $count = sysread($receipt, my $chunk, 4096);
    if (!defined $count) {
        next if $!{EAGAIN} || $!{EINTR};
        die "terminal.pl: read $fifo: $!\n";
    }
    $received .= $chunk;
}
