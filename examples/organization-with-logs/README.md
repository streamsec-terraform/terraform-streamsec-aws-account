# Organization with logs example

Connects the OUs `Production` and `Staging` of an AWS organization, the log buckets of the log archive account, and the EKS audit logs of the OUs, in one root. Use the credentials of the management account, and a role in the log archive account. Before the first apply, run `aws cloudformation activate-organizations-access` in the management account. With `wait_for`, set `kms_key_arn` for a bucket with a customer managed KMS key (see `modules/log-source`).
