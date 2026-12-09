#include "log.h"
#include "usart.h"

#define LOG_UART_TIMEOUT_MS  100U

void log_init(void)
{
  /* No stdio buffering: every printf goes straight to the UART */
  setvbuf(stdout, NULL, _IONBF, 0);
}

/* Overrides the weak _write in syscalls.c: send the whole chunk in one call
 * instead of byte-by-byte via __io_putchar. Blocking, do not call from ISRs. */
int _write(int file, char *ptr, int len)
{
  (void)file;
  if (len > 0)
  {
    HAL_UART_Transmit(&huart3, (uint8_t *)ptr, (uint16_t)len, LOG_UART_TIMEOUT_MS);
  }
  return len;
}
