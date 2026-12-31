/* macOS's shell clears DYLD variables. Set them after erlexec's shell starts. */
#include <stdlib.h>
#include <unistd.h>

int main(int argc, char *argv[])
{
    const char *program = getenv("ZEV_TEST_EXEC_PORT");
    const char *library = getenv("ZEV_TEST_GROUP_LIBRARY");
    const char *variable = getenv("ZEV_TEST_PRELOAD_VARIABLE");
    if (!program || !library || !variable || setenv(variable, library, 1) < 0)
        return 127;
    argv[0] = (char *)program;
    execv(program, argv);
    return 127;
}
