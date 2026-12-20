# post_mbp_configurator_site

The "MacBook Configurator" Experience Cloud site (Build Your Own, LWR): its Home page holds the
`c:rlmProductConfigurator` component from `unpackaged/post_mbp_configurator`. Deploy that bundle first.

- The site is **open to guests** (public access on the Home and Thank You pages) so a customer can order without an account. The guest profile in `profiles/` grants Apex access to the two controllers only. Read decision 3 of the feature doc before deploying.
- Pages: Home (the configurator and checkout) and Thank You (`/thank-you?t=<token>`).
- `networks/MacBook Configurator.network-meta.xml` carries a **placeholder** sender email
  (`mbp-configurator-sender@example.com`). Replace it with the org's real value for the deploy and never
  commit the real one; the `patch_network_email_for_deploy` and `revert_network_email_after_deploy` tasks
  do this for the other sites.
- Not wired into a CCI flow yet. Steps are in the feature doc, "Setting it up in another org".
