/*
 * waitmulti.c: waits on two events forever, the way a game's or Steam's
 * worker threads do. Used by stranded-processes.sh.
 *
 * x86_64-w64-mingw32-gcc -O2 -o waitmulti.exe waitmulti.c
 */
#include <windows.h>
#include <stdio.h>

int main(void)
{
    HANDLE events[2];
    events[0] = CreateEventW(NULL, FALSE, FALSE, NULL);
    events[1] = CreateEventW(NULL, FALSE, FALSE, NULL);
    printf("waiting\n");
    fflush(stdout);
    for (;;)
    {
        DWORD result = WaitForMultipleObjects(2, events, FALSE, 100);
        if (result != WAIT_TIMEOUT)
        {
            static int reported;
            if (reported++ < 3)
            {
                printf("wait returned %lu err %lu\n", result, GetLastError());
                fflush(stdout);
            }
        }
    }
    return 0;
}
