// SPDX-License-Identifier: GPL-2.0
/*
 * Minimal Linux NFC generic-netlink client for the Meizu 17 Pro (m2091)
 * NXP SN100U controller exposed by the mainline nxp-nci driver.
 *
 * Build: gcc -O2 -Wall -o m2091-nfc m2091-nfc.c
 */
#define _GNU_SOURCE
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>
#include <linux/genetlink.h>
#include <linux/netlink.h>
#include <linux/nfc.h>

#ifndef NLA_OK
#define NLA_OK(nla, len) \
	((len) >= (int)sizeof(struct nlattr) && \
	 (nla)->nla_len >= sizeof(struct nlattr) && \
	 (nla)->nla_len <= (len))
#define NLA_NEXT(nla, attrlen) \
	((attrlen) -= NLA_ALIGN((nla)->nla_len), \
	 (struct nlattr *)(((char *)(nla)) + NLA_ALIGN((nla)->nla_len)))
#endif

static unsigned int all_protocols(void)
{
	return NFC_PROTO_JEWEL_MASK | NFC_PROTO_MIFARE_MASK |
	       NFC_PROTO_FELICA_MASK | NFC_PROTO_ISO14443_MASK |
	       NFC_PROTO_ISO14443_B_MASK | NFC_PROTO_NFC_DEP_MASK;
}

static int send_msg(int fd, void *buf, size_t len)
{
	struct sockaddr_nl sa = { .nl_family = AF_NETLINK };
	struct iovec iov = { .iov_base = buf, .iov_len = len };
	struct msghdr msg = { .msg_name = &sa, .msg_namelen = sizeof(sa),
			      .msg_iov = &iov, .msg_iovlen = 1 };

	return sendmsg(fd, &msg, 0);
}

static int recv_msg(int fd, void *buf, size_t len)
{
	struct sockaddr_nl sa;
	struct iovec iov = { .iov_base = buf, .iov_len = len };
	struct msghdr msg = { .msg_name = &sa, .msg_namelen = sizeof(sa),
			      .msg_iov = &iov, .msg_iovlen = 1 };

	return recvmsg(fd, &msg, 0);
}

static struct nlattr *find_attr(struct nlattr *attrs, int len, int type)
{
	for (struct nlattr *a = attrs; NLA_OK(a, len); a = NLA_NEXT(a, len))
		if ((a->nla_type & NLA_TYPE_MASK) == type)
			return a;
	return NULL;
}

static int resolve_family(int fd, unsigned int *event_group)
{
	char buf[2048] = { 0 };
	struct nlmsghdr *nlh = (void *)buf;
	struct genlmsghdr *gh = (void *)(nlh + 1);
	struct nlattr *a;
	int n;

	nlh->nlmsg_type = GENL_ID_CTRL;
	nlh->nlmsg_flags = NLM_F_REQUEST;
	nlh->nlmsg_seq = 1;
	gh->cmd = CTRL_CMD_GETFAMILY;
	gh->version = 1;
	a = (void *)(gh + 1);
	a->nla_type = CTRL_ATTR_FAMILY_NAME;
	a->nla_len = NLA_HDRLEN + strlen(NFC_GENL_NAME) + 1;
	strcpy((char *)a + NLA_HDRLEN, NFC_GENL_NAME);
	nlh->nlmsg_len = NLMSG_HDRLEN + GENL_HDRLEN + NLA_ALIGN(a->nla_len);
	if (send_msg(fd, buf, nlh->nlmsg_len) < 0)
		return -1;
	n = recv_msg(fd, buf, sizeof(buf));
	if (n < 0)
		return -1;
	nlh = (void *)buf;
	gh = (void *)(nlh + 1);
	int len = nlh->nlmsg_len - NLMSG_HDRLEN - GENL_HDRLEN;
	a = find_attr((void *)(gh + 1), len, CTRL_ATTR_FAMILY_ID);
	if (!a)
		return -1;
	int fam = *(unsigned short *)((char *)a + NLA_HDRLEN);
	if (event_group) {
		*event_group = 0;
		struct nlattr *groups = find_attr((void *)(gh + 1), len,
						   CTRL_ATTR_MCAST_GROUPS);
		int glen = groups ? groups->nla_len - NLA_HDRLEN : 0;
		for (struct nlattr *g = (void *)((char *)groups + NLA_HDRLEN);
		     groups && NLA_OK(g, glen); g = NLA_NEXT(g, glen)) {
			int nlen = g->nla_len - NLA_HDRLEN;
			struct nlattr *gn = find_attr((void *)((char *)g + NLA_HDRLEN),
						      nlen, CTRL_ATTR_MCAST_GRP_NAME);
			struct nlattr *gi = find_attr((void *)((char *)g + NLA_HDRLEN),
						      nlen, CTRL_ATTR_MCAST_GRP_ID);
			if (gn && gi && !strcmp((char *)gn + NLA_HDRLEN,
						NFC_GENL_MCAST_EVENT_NAME)) {
				*event_group = *(unsigned int *)((char *)gi + NLA_HDRLEN);
				break;
			}
		}
	}
	return fam;
}

static int nfc_ack(int fd, int fam, unsigned int cmd, unsigned int protocols)
{
	char buf[512] = { 0 };
	struct nlmsghdr *nlh = (void *)buf;
	struct genlmsghdr *gh = (void *)(nlh + 1);
	struct nlattr *a;
	int n;

	nlh->nlmsg_type = fam;
	nlh->nlmsg_flags = NLM_F_REQUEST | NLM_F_ACK;
	nlh->nlmsg_seq = 2;
	gh->cmd = cmd;
	gh->version = NFC_GENL_VERSION;
	a = (void *)(gh + 1);
	a->nla_type = NFC_ATTR_DEVICE_INDEX;
	a->nla_len = NLA_HDRLEN + 4;
	*(unsigned int *)((char *)a + NLA_HDRLEN) = 0;
	int off = NLA_ALIGN(a->nla_len);
	if (cmd == NFC_CMD_START_POLL) {
		struct nlattr *b = (void *)((char *)a + off);
		b->nla_type = NFC_ATTR_PROTOCOLS;
		b->nla_len = NLA_HDRLEN + 4;
		*(unsigned int *)((char *)b + NLA_HDRLEN) = protocols;
		off += NLA_ALIGN(b->nla_len);
	}
	nlh->nlmsg_len = NLMSG_HDRLEN + GENL_HDRLEN + off;
	if (send_msg(fd, buf, nlh->nlmsg_len) < 0)
		return -1;
	n = recv_msg(fd, buf, sizeof(buf));
	if (n < 0)
		return -1;
	for (nlh = (void *)buf; NLMSG_OK(nlh, n); nlh = NLMSG_NEXT(nlh, n)) {
		if (nlh->nlmsg_type == NLMSG_ERROR) {
			struct nlmsgerr *e = (void *)NLMSG_DATA(nlh);
			if (e->error) {
				errno = -e->error;
				return -1;
			}
			return 0;
		}
	}
	return 0;
}

static void print_hex(const unsigned char *p, int n)
{
	for (int i = 0; i < n; i++)
		printf("%02x", p[i]);
}

static void dump_events(char *buf, int n, int fam)
{
	for (struct nlmsghdr *nlh = (void *)buf; NLMSG_OK(nlh, n);
	     nlh = NLMSG_NEXT(nlh, n)) {
		if (nlh->nlmsg_type != fam)
			continue;
		struct genlmsghdr *gh = (void *)NLMSG_DATA(nlh);
		int len = nlh->nlmsg_len - NLMSG_HDRLEN - GENL_HDRLEN;
		printf("event=%u", gh->cmd);
		for (struct nlattr *a = (void *)(gh + 1); NLA_OK(a, len);
		     a = NLA_NEXT(a, len)) {
			int type = a->nla_type & NLA_TYPE_MASK;
			int plen = a->nla_len - NLA_HDRLEN;
			unsigned char *p = (unsigned char *)a + NLA_HDRLEN;
			if (type == NFC_ATTR_DEVICE_INDEX ||
			    type == NFC_ATTR_TARGET_INDEX ||
			    type == NFC_ATTR_PROTOCOLS) {
				if (plen >= 4)
					printf(" attr%d=%u", type,
					       *(unsigned int *)p);
			} else if (type == NFC_ATTR_TARGET_NFCID1 ||
				   type == NFC_ATTR_TARGET_SENS_RES ||
				   type == NFC_ATTR_TARGET_SEL_RES ||
				   type == NFC_ATTR_TARGET_SENSB_RES ||
				   type == NFC_ATTR_TARGET_SENSF_RES) {
				printf(" attr%d=", type);
				print_hex(p, plen);
			}
		}
		printf("\n");
		fflush(stdout);
		if (gh->cmd == NFC_EVENT_TARGETS_FOUND) {
			/* Target info is fetched separately via GET_TARGET. */
			printf("TARGETS_FOUND\n");
			fflush(stdout);
		}
	}
}

static int show_devices(int fd, int fam)
{
	char buf[4096] = { 0 };
	struct nlmsghdr *nlh = (void *)buf;
	struct genlmsghdr *gh = (void *)(nlh + 1);

	nlh->nlmsg_type = fam;
	nlh->nlmsg_flags = NLM_F_REQUEST | NLM_F_DUMP;
	nlh->nlmsg_seq = 3;
	gh->cmd = NFC_CMD_GET_DEVICE;
	gh->version = NFC_GENL_VERSION;
	nlh->nlmsg_len = NLMSG_HDRLEN + GENL_HDRLEN;
	if (send_msg(fd, buf, nlh->nlmsg_len) < 0) {
		perror("send");
		return 1;
	}
	for (;;) {
		int n = recv_msg(fd, buf, sizeof(buf));
		if (n < 0) {
			perror("recv");
			return 1;
		}
		for (nlh = (void *)buf; NLMSG_OK(nlh, n); nlh = NLMSG_NEXT(nlh, n)) {
			if (nlh->nlmsg_type == NLMSG_DONE)
				return 0;
			if (nlh->nlmsg_type == NLMSG_ERROR)
				continue;
			if (nlh->nlmsg_type != fam)
				continue;
			gh = (void *)NLMSG_DATA(nlh);
			int len = nlh->nlmsg_len - NLMSG_HDRLEN - GENL_HDRLEN;
			printf("device:");
			for (struct nlattr *a = (void *)(gh + 1); NLA_OK(a, len);
			     a = NLA_NEXT(a, len)) {
				int type = a->nla_type & NLA_TYPE_MASK;
				int plen = a->nla_len - NLA_HDRLEN;
				unsigned char *p = (unsigned char *)a + NLA_HDRLEN;
				if (type == NFC_ATTR_DEVICE_INDEX || type == NFC_ATTR_PROTOCOLS ||
				    type == NFC_ATTR_RF_MODE || type == NFC_ATTR_DEVICE_POWERED)
					printf(" attr%d=%u", type, plen == 4 ? *(unsigned int *)p : *p);
				else if (type == NFC_ATTR_DEVICE_NAME)
					printf(" name=%s", p);
			}
			printf("\n");
		}
	}
}

static void dump_targets(int fd, int fam, int dev_idx)
{
	char buf[4096] = { 0 };
	struct nlmsghdr *nlh = (void *)buf;
	struct genlmsghdr *gh = (void *)(nlh + 1);
	struct nlattr *a;
	struct timeval tv = { .tv_sec = 2 };

	nlh->nlmsg_type = fam;
	nlh->nlmsg_flags = NLM_F_REQUEST | NLM_F_DUMP;
	nlh->nlmsg_seq = 10;
	gh->cmd = NFC_CMD_GET_TARGET;
	gh->version = NFC_GENL_VERSION;
	a = (void *)(gh + 1);
	a->nla_type = NFC_ATTR_DEVICE_INDEX;
	a->nla_len = NLA_HDRLEN + 4;
	*(unsigned int *)((char *)a + NLA_HDRLEN) = dev_idx;
	nlh->nlmsg_len = NLMSG_HDRLEN + GENL_HDRLEN + NLA_ALIGN(a->nla_len);
	if (send_msg(fd, buf, nlh->nlmsg_len) < 0) {
		perror("send GET_TARGET");
		return;
	}
	setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
	for (;;) {
		int n = recv_msg(fd, buf, sizeof(buf));
		if (n < 0) {
			if (errno != EAGAIN && errno != EWOULDBLOCK)
				perror("recv GET_TARGET");
			return;
		}
		for (nlh = (void *)buf; NLMSG_OK(nlh, n); nlh = NLMSG_NEXT(nlh, n)) {
			if (nlh->nlmsg_type == NLMSG_DONE)
				return;
			if (nlh->nlmsg_type != fam)
				continue;
			gh = (void *)NLMSG_DATA(nlh);
			if (gh->cmd != NFC_CMD_GET_TARGET)
				continue;
			int len = nlh->nlmsg_len - NLMSG_HDRLEN - GENL_HDRLEN;
			printf("TARGET");
			for (struct nlattr *x = (void *)(gh + 1); NLA_OK(x, len);
			     x = NLA_NEXT(x, len)) {
				int type = x->nla_type & NLA_TYPE_MASK;
				int plen = x->nla_len - NLA_HDRLEN;
				unsigned char *p = (unsigned char *)x + NLA_HDRLEN;
				if (type == NFC_ATTR_TARGET_INDEX || type == NFC_ATTR_PROTOCOLS) {
					if (plen >= 4)
						printf(" %s=%u", type == NFC_ATTR_TARGET_INDEX ? "index" : "protocols",
						       *(unsigned int *)p);
				} else if (type == NFC_ATTR_TARGET_SENS_RES) {
					printf(" sens_res=%02x%02x", p[1], p[0]);
				} else if (type == NFC_ATTR_TARGET_SEL_RES) {
					printf(" sel_res=%02x", p[0]);
				} else if (type == NFC_ATTR_TARGET_NFCID1) {
					printf(" nfcid1=");
					print_hex(p, plen);
				} else if (type == NFC_ATTR_TARGET_SENSB_RES ||
					   type == NFC_ATTR_TARGET_SENSF_RES ||
					   type == NFC_ATTR_TARGET_ISO15693_UID) {
					printf(" attr%d=", type);
					print_hex(p, plen);
				}
			}
			printf("\n");
			fflush(stdout);
		}
	}
}

static void usage(const char *p)
{
	fprintf(stderr,
		"Usage: %s <up|down|listen [sec]|status>\n"
		"  up       power on NFC controller and run NCI reset/init\n"
		"  down     power off NFC controller\n"
		"  listen   power up + start polling + wait for a tag (default 30s)\n"
		"  status   list NFC devices and powered state\n", p);
}

int main(int argc, char **argv)
{
	const char *cmd = argc > 1 ? argv[1] : "status";
	int fd = socket(AF_NETLINK, SOCK_RAW, NETLINK_GENERIC);
	if (fd < 0) {
		perror("socket");
		return 1;
	}
	struct sockaddr_nl local = { .nl_family = AF_NETLINK };
	if (bind(fd, (void *)&local, sizeof(local)) < 0) {
		perror("bind");
		return 1;
	}
	unsigned int group = 0;
	int fam = resolve_family(fd, &group);
	if (fam < 0) {
		fprintf(stderr, "NFC generic netlink family not found (is nfc module loaded?)\n");
		return 1;
	}
	if (!strcmp(cmd, "status")) {
		return show_devices(fd, fam);
	} else if (!strcmp(cmd, "up") || !strcmp(cmd, "down")) {
		unsigned int ncmd = !strcmp(cmd, "up") ? NFC_CMD_DEV_UP : NFC_CMD_DEV_DOWN;
		if (nfc_ack(fd, fam, ncmd, 0) < 0) {
			if (!strcmp(cmd, "up") && errno == EALREADY) {
				printf("up: already up\n");
				return 0;
			}
			fprintf(stderr, "%s: %s\n", cmd, strerror(errno));
			return 1;
		}
		printf("%s: ok\n", cmd);
		return 0;
	} else if (!strcmp(cmd, "listen") || !strcmp(cmd, "poll")) {
		int sec = argc > 2 ? atoi(argv[2]) : 30;
		if (sec <= 0)
			sec = 30;
		if (group) {
			if (setsockopt(fd, SOL_NETLINK, NETLINK_ADD_MEMBERSHIP,
				       &group, sizeof(group)) < 0) {
				perror("NETLINK_ADD_MEMBERSHIP");
				return 1;
			}
		} else {
			fprintf(stderr, "warning: event multicast group not found\n");
		}
		if (nfc_ack(fd, fam, NFC_CMD_DEV_UP, 0) < 0 && errno != EALREADY) {
			fprintf(stderr, "up: %s\n", strerror(errno));
			return 1;
		}
		if (nfc_ack(fd, fam, NFC_CMD_START_POLL, all_protocols()) < 0) {
			fprintf(stderr, "poll: %s\n", strerror(errno));
			return 1;
		}
		printf("polling started (group=%u); tap an NFC tag within %ds...\n",
		       group, sec);
		fflush(stdout);
		struct timeval tv = { .tv_sec = sec };
		setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
		char buf[4096];
		for (;;) {
			int n = recv_msg(fd, buf, sizeof(buf));
			if (n < 0) {
				if (errno == EAGAIN || errno == EWOULDBLOCK) {
					printf("timeout: no target found\n");
					/* Cleanly stop polling before closing this socket. */
					nfc_ack(fd, fam, NFC_CMD_STOP_POLL, 0);
					return 1;
				}
				perror("recv");
				nfc_ack(fd, fam, NFC_CMD_STOP_POLL, 0);
				return 1;
			}
			for (struct nlmsghdr *nlh = (void *)buf; NLMSG_OK(nlh, n);
			     nlh = NLMSG_NEXT(nlh, n)) {
				if (nlh->nlmsg_type != fam)
					continue;
				struct genlmsghdr *gh = (void *)NLMSG_DATA(nlh);
				if (gh->cmd == NFC_EVENT_TARGETS_FOUND) {
					int len = nlh->nlmsg_len - NLMSG_HDRLEN - GENL_HDRLEN;
					struct nlattr *a = find_attr((void *)(gh + 1), len,
								     NFC_ATTR_DEVICE_INDEX);
					int dev_idx = a && a->nla_len >= NLA_HDRLEN + 4 ?
						*(unsigned int *)((char *)a + NLA_HDRLEN) : 0;
					printf("TARGETS_FOUND (dev=%d)\n", dev_idx);
					fflush(stdout);
					dump_targets(fd, fam, dev_idx);
					return 0;
				}
			}
		}
	}
	usage(argv[0]);
	return 1;
}
