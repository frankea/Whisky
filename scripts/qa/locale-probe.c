/*
 * locale-probe.c: records the locale a program sees, to check Locale
 * Override (#443). Writes one line to C:\locale-probe.txt, because a program
 * started with `wine start /unix` has no console Whisky can read.
 *
 * x86_64-w64-mingw32-gcc -O2 -o locale-probe.exe locale-probe.c
 *
 * Put it under drive_c/Program Files/<folder>/ so Installed Programs lists
 * it, set its Locale Override, run it from Whisky, then read the file:
 * "user=en-IN acp=1252 LC_ALL=en_IN.UTF-8" for a Custom en_IN.UTF-8.
 */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

int main(void)
{
    WCHAR name[LOCALE_NAME_MAX_LENGTH];
    const char *lc_all = getenv("LC_ALL");
    FILE *file;

    GetUserDefaultLocaleName(name, LOCALE_NAME_MAX_LENGTH);
    file = fopen("C:\\locale-probe.txt", "a");
    if (file)
    {
        fprintf(file, "user=%ls acp=%u LC_ALL=%s\n", name, GetACP(), lc_all ? lc_all : "(unset)");
        fclose(file);
    }
    return 0;
}
