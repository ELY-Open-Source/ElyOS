def elapse(seconds):
    """Lets `seconds` pass where the time is what the test checks: nothing changes in it, a rate over it, or the pace of input. A wait for a state is a wait_* call. The only sleep rule-test-no-sleep allows."""
    time.sleep(seconds)
