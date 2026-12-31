#include <stdio.h>

int main(void)
{
    long s = 0;
    int i;
    for (i = 0; i < 1000; i++) s += i;
    printf("Bonjour du C : %ld\n", s);
    return 0;
}
