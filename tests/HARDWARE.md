# Optional hardware smoke tests

The normal `./tests/run` suite uses isolated state and mocks. It does not need
a YubiKey and must not be pointed at a real registry or credential directory.

These manual checks cover the physical-authenticator boundary that mocks
cannot prove. Use temporary registries and agents, and use an existing
non-resident OpenSSH security-key credential. Do not enroll or regenerate it.

## Existing credential registration

1. Record the credential stub and public-key hashes, timestamps, sizes, and
   modes.
2. Leave exactly the intended YubiKey inserted. For the strongest association,
   make other FIDO authenticators unavailable.
3. Set a registry path inside a private temporary directory and run from the
   source checkout:

   ```bash
   ./bin/yk-register \
       --label smoke-test \
       --registry "$temporary_registry" \
       "$existing_sk_stub"
   ```

4. Complete the normal PIN/touch interaction and confirm the sign/verify proof
   and registry insertion succeed.
5. Run the exact command again. Confirm it performs another proof, exits zero,
   and does not rewrite the registry.
6. Confirm the credential stub and public key are byte-for-byte and
   metadata-for-metadata unchanged, and no proof artifacts remain.

## Agent integration

Start an isolated temporary `ssh-agent` and export its `SSH_AUTH_SOCK` and
`SSH_AGENT_PID`. Use the same temporary registry that received the existing
credential registration. Then, from the source checkout:

```bash
YUBIKIT_REGISTRY="$temporary_registry" ./bin/yk-agent-ensure
ssh-add -L
YUBIKIT_REGISTRY="$temporary_registry" ./bin/yk-agent-ensure
```

The first ensure should load and confirm the identity; the second should report
it already loaded. Stop only the isolated agent when finished.

## SSH wrapper

With that isolated agent still active, avoid a network connection while
checking transparent OpenSSH execution:

```bash
YUBIKIT_REGISTRY="$temporary_registry" ./bin/ssh-yk -G localhost
```

The wrapper should prepare the identity and then print OpenSSH's effective
configuration for `localhost`.
