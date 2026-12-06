The eventos app logs go to the CloudWatch log group /aws/ecs/urbaniqa-qa-eventos/app. Here are the ways to query them, from simplest to most powerful.

1. Tail live logs (most common)

Follow the log group (not a single task stream) so it keeps working across task replacements:

aws logs tail /aws/ecs/urbaniqa-qa-eventos/app --follow --profile urbani-qa --region us-east-2

- --since 30m / --since 2h — look back a window
- --format short — compact output
- The repo prints this exact command for you: make app-output APP=eventos → the logs line.

2. Filter for specific text (e.g. the Postgres error)

aws logs tail /aws/ecs/urbaniqa-qa-eventos/app --since 1h --filter-pattern "SecretsManager" \
  --profile urbani-qa --region us-east-2

Or grep locally:

aws logs tail /aws/ecs/urbaniqa-qa-eventos/app --since 1h --profile urbani-qa --region us-east-2 | grep -i error

3. CloudWatch Logs Insights (best for structured querying / aggregation)

Good for "show me all errors in the last hour" or counting:

aws logs start-query \
  --log-group-name /aws/ecs/urbaniqa-qa-eventos/app \
  --start-time $(date -v-1H +%s) \
  --end-time $(date +%s) \
  --query-string 'fields @timestamp, @message | filter @message like /ERROR/ | sort @timestamp desc | limit 50' \
  --profile urbani-qa --region us-east-2

That returns a queryId; fetch results with:

aws logs get-query-results --query-id <queryId> --profile urbani-qa --region us-east-2

(On macOS use date -v-1H; on Linux it's date -d '-1 hour'.)

4. A specific task's stream

If you want one task's logs (streams are named ecs/eventos/<task-id>):

aws logs tail /aws/ecs/urbaniqa-qa-eventos/app \
  --log-stream-names ecs/eventos/<task-id> --profile urbani-qa --region us-east-2

Caveat: that stream goes silent when the task is replaced — which is why --follow on the whole group is better for a flapping service.

Important context for eventos specifically
  
Two things that will affect what you see:

1. Follow the group, not a stream. eventos has been crash-looping on that Postgres secret error, so tasks are short-lived and each has its own stream. Tailing a single task stream will look "dead" the
moment that task is replaced. Use option 1 (group + --follow).
2. Retention is short. Earlier this session, log retention was set low (the cost-reduction work targeted 1–3 days; the rpm group showed 14 days — it varies). So Logs Insights queries only reach back
as far as retention allows. If you query a window older than retention, you'll get nothing.

To see the retention on this specific group:

aws logs describe-log-groups --log-group-name-prefix /aws/ecs/urbaniqa-qa-eventos/app \
  --query 'logGroups[0].retentionInDays' --profile urbani-qa --region us-east-2

Quickest thing for your current situation (checking whether the prod/UrbaniEventos/Postgres error is still happening):

aws logs tail /aws/ecs/urbaniqa-qa-eventos/app --since 15m --filter-pattern "Postgres" \
  --profile urbani-qa --region us-east-2
