# post_mbp_configurator

The MacBook Pro PROLED XDR on the generic configurator (`unpackaged/post_configurator`): one Configurator Profile record,
`customMetadata/RLM_ConfiguratorProfile.MBP_PROLED_XDR`. It holds only wording and shortcuts: the label and heading, the
"In the box" label for the power adapter Revenue Cloud adds, four presets, step hints, the attribute key prefix `mbp_`, the
cart account `MBP Web Carts` and `chip` as the performance attribute. Options, rules and prices come from Revenue Cloud.

Deploy `post_configurator` first (it defines the metadata type). The product data is in `datasets/sfdmu/mbp` and
`datasets/constraints/mbp`.

For another product, copy this record, change the Product Code and the wording, and delete what you do not need.
