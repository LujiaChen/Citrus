import Foundation

setvbuf(stdout, nil, _IONBF, 0)
verifyConversions()
verifyRoutes()
verifyFidelity()
verifyOrientation()
print(failureCount == 0 ? "All checks passed" : "\(failureCount) check(s) FAILED")
exit(failureCount == 0 ? 0 : 1)
