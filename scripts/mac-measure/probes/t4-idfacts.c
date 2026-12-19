// The Mac login sitting's identity probe (K-LA-13, and K-LA-9/10's login time), built by scripts/mac-measure/lib.sh
// (mm_t4_build idfacts). Reads only, shows nothing: one line of the login identity the design's window rests on.
//   idfacts [TAG]   at= (wall clock, epoch s) cont= (continuous clock, s) tag= pid= ppid= bootsessionuuid= boottime=
//                   asid= console_login= (the utmpx `console` entry's time, epoch s) utmpx_owner= (/var/run/utmpx's uid)
#include <bsm/audit.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>
#include <utmpx.h>

int main(int argc, char **argv) {
    char uuid[64] = "unreadable";
    size_t size = sizeof uuid;
    if (sysctlbyname("kern.bootsessionuuid", uuid, &size, NULL, 0) != 0) strcpy(uuid, "unreadable");
    struct timeval boot = {0};
    size = sizeof boot;
    if (sysctlbyname("kern.boottime", &boot, &size, NULL, 0) != 0) boot.tv_sec = -1;
    auditinfo_addr_t audit = {0};
    long asid = getaudit_addr(&audit, sizeof audit) == 0 ? (long)audit.ai_asid : -1;
    long login = -1;
    struct utmpx *entry;
    setutxent();
    while ((entry = getutxent()) != NULL) {
        if (entry->ut_type == USER_PROCESS && strcmp(entry->ut_line, "console") == 0) login = (long)entry->ut_tv.tv_sec;
    }
    endutxent();
    struct stat file;
    long owner = stat("/var/run/utmpx", &file) == 0 ? (long)file.st_uid : -1;
    mach_timebase_info_data_t base;
    mach_timebase_info(&base);
    double cont = (double)mach_continuous_time() * base.numer / base.denom / 1e9;
    printf("at=%ld cont=%.1f tag=%s pid=%d ppid=%d bootsessionuuid=%s boottime=%ld asid=%ld console_login=%ld utmpx_owner=%ld\n",
           (long)time(NULL), cont, argc > 1 ? argv[1] : "-", getpid(), getppid(), uuid, (long)boot.tv_sec, asid, login, owner);
    return 0;
}
