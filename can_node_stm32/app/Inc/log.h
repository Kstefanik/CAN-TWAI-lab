#ifndef LOG_H
#define LOG_H

/*
 * Minimal logging over USART3 (ST-LINK virtual COM port, 115200 8N1).
 * printf() is also redirected there.
 *
 * Output format (ESP-IDF style):  I (12345) tag: message
 *   12345 = HAL tick in ms
 */

#include <stdio.h>
#include "main.h"

void log_init(void);

#define LOG_FMT(lvl, tag, fmt) lvl " (%lu) %s: " fmt "\r\n"

#define LOGE(tag, fmt, ...) printf(LOG_FMT("E", tag, fmt), HAL_GetTick(), tag, ##__VA_ARGS__)
#define LOGW(tag, fmt, ...) printf(LOG_FMT("W", tag, fmt), HAL_GetTick(), tag, ##__VA_ARGS__)
#define LOGI(tag, fmt, ...) printf(LOG_FMT("I", tag, fmt), HAL_GetTick(), tag, ##__VA_ARGS__)

#endif /* LOG_H */
