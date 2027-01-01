# Host session primitives, development interface 1

[Ternlo #165](https://github.com/gonz0w/Ternlo/issues/165) pairs with
[Packages #45](https://github.com/gonz0w/Ternlo-Packages/issues/45). This
reviewed-source experiment has no public package capability, registry entry
or runtime loader. The application explicitly includes the fixed host
source in a disposable local BEAM instance. Never pass the module or its
references into generated code.

One trusted sensitive owner process opens a single slot for a fixed local
recipient and private channel. The owner holds the process-local state,
including a verifier and pending delivery. Stage uses OTP strong randomness
for 32 bytes. Collect removes the pending material before handing it to the
recipient. Only a timely acknowledgement permits presentation. The recipient
holds the bytes and answers fresh owner challenges. Verification compares
fixed-size digests with the OTP equality primitive. Invalidate drops the
slot. The adapter owns the transport lifetime and invalidates pending actions.
Discard the owner on unknown delivery. No recovery of credentials on restart.

The owner uses nonnegative elapsed milliseconds. Convert each absolute
VM monotonic request deadline once. Stage and collection share the original
budget of at most two seconds. A later request may present the credential
but cannot revive a pending delivery. These local bounds do not interrupt
a stalled VM or establish durable time. The interface assumes trusted
first-party processes, not isolation from arbitrary code in the VM.
The paired adapter owns application policy, rechecks, expiry, storage,
redaction and the protected effect. No HTTP, persisted credentials,
identity provider, shared backend or deployment is part of this fixture.

From `compiler/` run

```sh
mix format --check-formatted ops/hosts/session_primitives.exs test/session_primitives_test.exs
mix test --warnings-as-errors test/session_primitives_test.exs
```

Check both repositories together before proposing a supported development
pin. Remove the explicit source inclusion and stop the disposable host to
retire the experiment. There is no fallback provider.
