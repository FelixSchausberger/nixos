// MTA-STS policy for schausberger.dev.
//
// RFC 8461 fixes the URL at https://mta-sts.<policy-domain>/.well-known/mta-sts.txt
// and senders MUST NOT follow redirects, so the Worker answers exactly that path
// with a 200 and everything else with 404. The mx pattern is the one mailbox.org
// publishes for its own domain: a single left-most label wildcard matches
// mxext1..4.mailbox.org today and survives a host rename without a policy edit.
//
// max_age is one week: long enough that senders rarely refetch, short enough
// that a policy mistake ages out within a reporting cycle. Senders key their
// cached policy on the _mta-sts TXT id, so bump that record in the same deploy
// whenever this text changes.
const POLICY = `version: STSv1
mode: enforce
mx: *.mailbox.org
max_age: 604800
`;

export default {
  fetch(request) {
    const { pathname } = new URL(request.url);
    if (request.method !== "GET" || pathname !== "/.well-known/mta-sts.txt") {
      return new Response("not found\n", {
        status: 404,
        headers: {"content-type": "text/plain"},
      });
    }
    return new Response(POLICY, {
      headers: {"content-type": "text/plain"},
    });
  },
};
