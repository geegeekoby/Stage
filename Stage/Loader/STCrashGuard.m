#import "STCrashGuard.h"
#include <signal.h>
#include <fcntl.h>
#include <unistd.h>
#include <string.h>
#include <stdlib.h>

static int gLogFD = -1;
static char gStep[512] = "starting";
static const int gSignals[] = { SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGFPE, SIGTRAP, SIGSYS };

static void STWrite(const char *text) {
    if (gLogFD >= 0 && text) (void)write(gLogFD, text, strlen(text));
}

static void STSignalHandler(int sig) {
    char number[12];
    int value = sig, index = 10;
    number[11] = 0;
    do { number[index--] = (char)('0' + value % 10); value /= 10; } while (value > 0 && index >= 0);
    STWrite("!!! Stage crashed with signal ");
    STWrite(&number[index + 1]);
    STWrite(" during: ");
    STWrite(gStep);
    STWrite("\n");
    if (gLogFD >= 0) fsync(gLogFD);
    signal(sig, SIG_DFL);
    raise(sig);
}

@implementation STCrashGuard

+ (void)installWithLogPath:(NSString *)path {
    gLogFD = open(path.fileSystemRepresentation, O_WRONLY | O_APPEND | O_CREAT, 0644);
    [self enableAltStackOnCurrentThread];
    struct sigaction action;
    memset(&action, 0, sizeof(action));
    action.sa_handler = STSignalHandler;
    action.sa_flags = SA_ONSTACK;
    sigemptyset(&action.sa_mask);
    for (size_t i = 0; i < sizeof(gSignals) / sizeof(gSignals[0]); i++) sigaction(gSignals[i], &action, NULL);
}

+ (void)setStep:(NSString *)step {
    const char *text = step.UTF8String;
    strlcpy(gStep, text ? text : "", sizeof(gStep));
}

+ (void)enableAltStackOnCurrentThread {
    stack_t stack;
    stack.ss_size = 128 * 1024;
    stack.ss_sp = malloc(stack.ss_size);
    stack.ss_flags = 0;
    if (stack.ss_sp) sigaltstack(&stack, NULL);
}

@end
