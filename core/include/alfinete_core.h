#ifndef ALFINETE_CORE_H
#define ALFINETE_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Todas as funções bloqueiam: chame fora da thread principal.
// As que devolvem char* devolvem NULL em caso de sucesso, ou "CODIGO|detalhe".
// Libere o texto com alf_string_free.

typedef struct AlfHost AlfHost;

void alf_string_free(char *text);
void alf_data_free(uint8_t *data, size_t len);

// Pareamento no próprio iPhone (iOS 27+).
AlfHost *alf_pair_prepare(const char *name, char **out_service_id, uint8_t **out_txt, size_t *out_txt_len);
char *alf_pair_accept(const AlfHost *host, int32_t fd, uint8_t **out_pairing, size_t *out_len);
void alf_pair_free(AlfHost *host);

// Conexão e simulação.
char *alf_open(const uint8_t *pairing, size_t len, const char *host_name, const char *ip, uint16_t port);
char *alf_image_ready(bool cryptex, bool *out_ready);
char *alf_image_mount(bool cryptex, const char *directory);
char *alf_start(double latitude, double longitude);
char *alf_move(double latitude, double longitude);
bool alf_is_alive(void);
char *alf_stop(void);

#endif
