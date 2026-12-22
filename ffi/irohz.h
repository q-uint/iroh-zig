#ifndef IROHZ_H
#define IROHZ_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef enum {
    IROHZ_OK = 0,
    IROHZ_PENDING,
    IROHZ_CLOSED,
    IROHZ_INVALID_ARGUMENT,
    IROHZ_IO,
    IROHZ_BIND,
    IROHZ_CONNECT,
    IROHZ_ACCEPT,
    IROHZ_CONNECTION,
    IROHZ_READ,
    IROHZ_WRITE,
    /* The op was canceled or the runtime freed before it completed. */
    IROHZ_CANCELED,
} irohz_status;

typedef struct irohz_error irohz_error;
typedef struct irohz_runtime irohz_runtime;
typedef struct irohz_op irohz_op;
typedef struct irohz_endpoint irohz_endpoint;
typedef struct irohz_connection irohz_connection;
typedef struct irohz_bi irohz_bi;
typedef struct irohz_send irohz_send;
typedef struct irohz_recv irohz_recv;
typedef struct irohz_buffer irohz_buffer;
typedef struct irohz_close irohz_close;
typedef struct irohz_strings irohz_strings;

typedef struct {
    const uint8_t *ptr;
    size_t len;
} irohz_bytes;

typedef enum {
    IROHZ_RELAY_DISABLED = 0,
    IROHZ_RELAY_DEFAULT,
    IROHZ_RELAY_STAGING,
    /* Uses `relay_urls`. */
    IROHZ_RELAY_CUSTOM,
} irohz_relay_mode;

/* Keys are 32 bytes. */
typedef struct {
    const irohz_bytes *alpns;
    size_t alpns_len;
    /* "ip:port" per address family, NULL for the unspecified address. */
    const char *bind_v4;
    const char *bind_v6;
    /* NULL generates a new key. */
    const uint8_t *secret_key;
    irohz_relay_mode relay_mode;
    const irohz_bytes *relay_urls;
    size_t relay_urls_len;
    /* Publish and resolve addresses through n0's DNS, as iroh's N0 preset does. */
    bool n0_dns;
    /* Find endpoints on the local network. */
    bool mdns;
} irohz_bind_options;

typedef struct {
    const uint8_t *id;
    /* "ip:port" */
    const irohz_bytes *ip_addrs;
    size_t ip_addrs_len;
    const irohz_bytes *relay_urls;
    size_t relay_urls_len;
} irohz_addr;

/* Logs to stderr, filtered by IROH_LOG. Only the first call has an effect. */
void irohz_enable_tracing(void);

/* Every `err` argument may be NULL. A returned error must be freed. */
const char *irohz_error_message(const irohz_error *err);
void irohz_error_free(irohz_error *err);

size_t irohz_strings_len(const irohz_strings *s);
const char *irohz_strings_get(const irohz_strings *s, size_t i);
void irohz_strings_free(irohz_strings *s);

/* Accept hex or base32. Public keys must be valid curve points. */
irohz_status irohz_public_key_parse(const char *s, uint8_t *out, irohz_error **err);
irohz_status irohz_secret_key_parse(const char *s, uint8_t *out, irohz_error **err);

irohz_status irohz_runtime_new(irohz_runtime **out, irohz_error **err);
/* Free last, after all endpoints and connections. Does not wait for the
 * runtime's threads. Pending ops complete with IROHZ_CANCELED. */
void irohz_runtime_free(irohz_runtime *rt);

/* The fd becomes readable once the op is done. Read into an 8 byte buffer,
 * then take the result. Memory passed to an op must stay valid until then,
 * also after irohz_op_cancel. */
int irohz_op_fd(const irohz_op *op);
/* Returns IROHZ_PENDING until the op is done. `out` receives the result
 * handle, its type depends on the call that created the op. The result can
 * be taken once. */
irohz_status irohz_op_result(irohz_op *op, void **out, irohz_error **err);
/* Stops the op. The fd still becomes readable once it has ended, and the
 * result is there if it completed first. */
void irohz_op_cancel(const irohz_op *op);
/* True once the op has ended. For when the fd cannot be read. */
bool irohz_op_done(const irohz_op *op);
/* Cancels the op if still pending and drops a result not taken. */
void irohz_op_free(irohz_op *op);

/* Result: irohz_endpoint. */
irohz_status irohz_endpoint_bind(const irohz_runtime *rt, const irohz_bind_options *opts, irohz_op **out, irohz_error **err);
/* Result: irohz_connection. */
irohz_status irohz_endpoint_connect(const irohz_runtime *rt, const irohz_endpoint *ep, const irohz_addr *addr, irohz_bytes alpn, irohz_op **out, irohz_error **err);
/* Result: irohz_connection. Completes with IROHZ_CLOSED once the endpoint is closed. */
irohz_status irohz_endpoint_accept(const irohz_runtime *rt, const irohz_endpoint *ep, irohz_op **out, irohz_error **err);
/* Result: none. Completes once a relay server has accepted the endpoint. */
irohz_status irohz_endpoint_online(const irohz_runtime *rt, const irohz_endpoint *ep, irohz_op **out, irohz_error **err);
/* Result: none. Tells the endpoint the network may have changed. */
irohz_status irohz_endpoint_network_change(const irohz_runtime *rt, const irohz_endpoint *ep, irohz_op **out, irohz_error **err);
/* Result: none. */
irohz_status irohz_endpoint_close(const irohz_runtime *rt, const irohz_endpoint *ep, irohz_op **out, irohz_error **err);
void irohz_endpoint_free(irohz_endpoint *ep);
void irohz_endpoint_id(const irohz_endpoint *ep, uint8_t *out);
/* Every bound socket as "ip:port". */
irohz_strings *irohz_endpoint_bound_addrs(const irohz_endpoint *ep);
/* The addresses this endpoint can currently be reached at. */
void irohz_endpoint_addr(const irohz_endpoint *ep, irohz_strings **ip_addrs, irohz_strings **relay_urls);

void irohz_connection_free(irohz_connection *conn);
void irohz_connection_remote_id(const irohz_connection *conn, uint8_t *out);
/* The ALPN the peers agreed on, valid while the connection is. */
const uint8_t *irohz_connection_alpn(const irohz_connection *conn, size_t *len);
irohz_status irohz_connection_close(const irohz_connection *conn, uint64_t code, irohz_bytes reason, irohz_error **err);
/* Result: irohz_close. Completes once the connection is closed by either side. */
irohz_status irohz_connection_closed(const irohz_runtime *rt, const irohz_connection *conn, irohz_op **out, irohz_error **err);
/* Returns false unless the peer closed with an application code. `reason`
 * stays valid until the close is freed. */
bool irohz_close_application(const irohz_close *close, uint64_t *code, irohz_bytes *reason);
const char *irohz_close_message(const irohz_close *close);
void irohz_close_free(irohz_close *close);
/* 0 while no path is selected. */
uint64_t irohz_connection_rtt_ns(const irohz_connection *conn);
double irohz_connection_packet_loss(const irohz_connection *conn);
/* 0 if datagrams are unsupported by the peer or disabled. */
size_t irohz_connection_max_datagram_size(const irohz_connection *conn);
irohz_status irohz_connection_send_datagram(const irohz_connection *conn, irohz_bytes data, irohz_error **err);
/* Result: irohz_buffer. */
irohz_status irohz_connection_read_datagram(const irohz_runtime *rt, const irohz_connection *conn, irohz_op **out, irohz_error **err);
/* Result: irohz_send. */
irohz_status irohz_connection_open_uni(const irohz_runtime *rt, const irohz_connection *conn, irohz_op **out, irohz_error **err);
/* Result: irohz_recv. Only completes once the peer has sent data on the stream. */
irohz_status irohz_connection_accept_uni(const irohz_runtime *rt, const irohz_connection *conn, irohz_op **out, irohz_error **err);
/* Result: irohz_bi. */
irohz_status irohz_connection_open_bi(const irohz_runtime *rt, const irohz_connection *conn, irohz_op **out, irohz_error **err);
/* Result: irohz_bi. Only completes once the peer has sent data on the stream. */
irohz_status irohz_connection_accept_bi(const irohz_runtime *rt, const irohz_connection *conn, irohz_op **out, irohz_error **err);

/* Consumes `bi`. */
void irohz_bi_split(irohz_bi *bi, irohz_send **send, irohz_recv **recv);

/* Result: none. */
irohz_status irohz_send_write(const irohz_runtime *rt, const irohz_send *send, irohz_bytes data, irohz_op **out, irohz_error **err);
irohz_status irohz_send_finish(const irohz_send *send, irohz_error **err);
uint64_t irohz_send_id(const irohz_send *send);
void irohz_send_free(irohz_send *send);

/* Result: none. Reads into `buf` and stores the count in `read`, 0 at the
 * end of the stream. */
irohz_status irohz_recv_read(const irohz_runtime *rt, const irohz_recv *recv, uint8_t *buf, size_t len, size_t *read, irohz_op **out, irohz_error **err);
/* Result: irohz_buffer. Fails if the stream is longer than `limit`. */
irohz_status irohz_recv_read_to_end(const irohz_runtime *rt, const irohz_recv *recv, size_t limit, irohz_op **out, irohz_error **err);
uint64_t irohz_recv_id(const irohz_recv *recv);
void irohz_recv_free(irohz_recv *recv);

const uint8_t *irohz_buffer_data(const irohz_buffer *buf, size_t *len);
void irohz_buffer_free(irohz_buffer *buf);

#endif
