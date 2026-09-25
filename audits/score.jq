# The "sovereignty score" is not a product. It is this file.
#   ./audits/audit.sh --from-dir . | jq -f audits/score.jq
#
# 100 minus 25 per critical finding and 5 per high finding, floored at 0.
# Change the weights to match your own risk appetite; that is the point of
# emitting JSON rather than a number.
{
  score: ([100 - ( ([.tenants[].findings[] | select(.severity=="critical")] | length) * 25 )
               - ( ([.tenants[].findings[] | select(.severity=="high")]     | length) * 5  ), 0] | max),
  tenants: .summary.tenants,
  failed: .summary.failed,
  worstFindings: [.tenants[].findings[] | select(.severity=="critical") | .code] | unique
}
