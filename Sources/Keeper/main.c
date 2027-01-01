#include <LeaseKit.h>
#include <unistd.h>
#include <stdlib.h>
int main(int argc, char **argv) {
    if (argc != 4) return 4;
    return sp_watch(STDIN_FILENO, STDOUT_FILENO, atoi(argv[1]), atoi(argv[2]), strtoull(argv[3], NULL, 10));
}
