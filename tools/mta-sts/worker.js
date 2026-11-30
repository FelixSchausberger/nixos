// MTA-STS policy for schausberger.dev.
//
// RFC 8461 fixes the URL at https://mta-sts.<policy-domain>/.well-known/mta-sts.txt
// and senders MUST NOT follow redirects, so the Worker answers exactly that path
// with a 200 and everything else with 404. The mx pattern is the one mailbox.org
// publishes for its own domain: a single left-most label wildcard matches
// mxext1..4.mailbox.org today and survives a host rename without a policy edit.
//
// max_age starts at one day so a policy mistake expires quickly; raise it to
// 604800 after a week of clean TLS-RPT reports, and bump the _mta-sts TXT id in
// the same change.
const POLICY = `version: STSv1
mode: enforce
mx: *.mailbox.org
max_age: 86400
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
