# Prints how many leaked blocks in a leaks(1) report belong to us, i.e. excluding the
# 48-byte weak reference Apple's XCTest harness leaks in startRuntimeIssueDetection().
# leaks' own -exclude filters that block only some of the time.
/^Process [0-9]+: [0-9]+ leaks? for/ { total = $3 }
/^STACK OF [0-9]+ INSTANCES? OF/     { count = $3; in_stack = 1; harness = 0; next }
in_stack && /startRuntimeIssueDetection/ { harness = 1 }
in_stack && /^====/                  { if (harness) ignored += count; in_stack = 0 }
END                                  { print total - ignored }
