/*
 * CAN test sender: transmits one standard frame periodically so the
 * ESP32 TWAI listener (twai_node_esp32) can verify the CAN <-> TWAI link.
 */

#include "app_main.h"
#include "main.h"
#include "can.h"
#include "log.h"

#define CAN_TEST_STD_ID     0x100U  /* must fall in ESP32 filter: id 0x100, mask 0x7F0 */
#define CAN_TEST_PERIOD_MS  500U

static const char *TAG = "can_tx";

static void log_can_status(void)
{
  uint32_t esr = hcan1.Instance->ESR;
  LOGW(TAG, "TX mailboxes full | TEC=%lu REC=%lu%s%s LEC=%lu HAL_err=0x%08lx",
       (esr & CAN_ESR_TEC) >> CAN_ESR_TEC_Pos,
       (esr & CAN_ESR_REC) >> CAN_ESR_REC_Pos,
       (esr & CAN_ESR_EPVF) ? " ERR_PASSIVE" : "",
       (esr & CAN_ESR_BOFF) ? " BUS_OFF" : "",
       (esr & CAN_ESR_LEC) >> CAN_ESR_LEC_Pos,  /* 3 = ACK error */
       HAL_CAN_GetError(&hcan1));
}

void app_main(void)
{
  log_init();
  LOGI(TAG, "==== STM32 CAN test sender starting ====");

  /* bxCAN needs no filter for TX; start the peripheral (leaves INIT mode) */
  if (HAL_CAN_Start(&hcan1) != HAL_OK)
  {
    LOGE(TAG, "HAL_CAN_Start failed, HAL_err=0x%08lx", HAL_CAN_GetError(&hcan1));
    Error_Handler();
  }
  LOGI(TAG, "CAN1 started, 1 Mbit/s, sending ID 0x%03X every %u ms",
       (unsigned)CAN_TEST_STD_ID, (unsigned)CAN_TEST_PERIOD_MS);

  CAN_TxHeaderTypeDef tx_header = {
    .StdId = CAN_TEST_STD_ID,
    .ExtId = 0,
    .IDE = CAN_ID_STD,
    .RTR = CAN_RTR_DATA,
    .DLC = 8,
    .TransmitGlobalTime = DISABLE,
  };
  uint8_t tx_data[8] = {0xDE, 0xAD, 0xBE, 0xEF, 0x00, 0x00, 0x00, 0x00};
  uint32_t tx_mailbox;
  uint32_t counter = 0;

  while (1)
  {
    /* bytes 4..7: big-endian frame counter, so dropped frames are visible on the ESP32 log */
    tx_data[4] = (uint8_t)(counter >> 24);
    tx_data[5] = (uint8_t)(counter >> 16);
    tx_data[6] = (uint8_t)(counter >> 8);
    tx_data[7] = (uint8_t)(counter);

    if (HAL_CAN_GetTxMailboxesFreeLevel(&hcan1) == 0U)
    {
      /* mailboxes full = frames not leaving the controller (no ACK / bus error) */
      HAL_GPIO_WritePin(LD3_GPIO_Port, LD3_Pin, GPIO_PIN_SET);  /* red */
      log_can_status();
    }
    else if (HAL_CAN_AddTxMessage(&hcan1, &tx_header, tx_data, &tx_mailbox) != HAL_OK)
    {
      HAL_GPIO_WritePin(LD3_GPIO_Port, LD3_Pin, GPIO_PIN_SET);
      LOGE(TAG, "HAL_CAN_AddTxMessage failed, HAL_err=0x%08lx", HAL_CAN_GetError(&hcan1));
    }
    else
    {
      LOGI(TAG, "TX #%lu: %03lX [%lu] %02X %02X %02X %02X %02X %02X %02X %02X",
           counter, tx_header.StdId, tx_header.DLC,
           tx_data[0], tx_data[1], tx_data[2], tx_data[3],
           tx_data[4], tx_data[5], tx_data[6], tx_data[7]);
      counter++;
      HAL_GPIO_TogglePin(LD1_GPIO_Port, LD1_Pin);   /* green: frame queued */
      HAL_GPIO_WritePin(LD3_GPIO_Port, LD3_Pin, GPIO_PIN_RESET);
    }

    HAL_Delay(CAN_TEST_PERIOD_MS);
  }
}
