/// Canonical JSON baselines captured before #550, with durations normalized.
enum ExplainJSONGolden {
  static let bytes: [String: String] = [
    "deep-failure":
      #"{"command":"explain","error":{"code":"transport","http_status":null,"message":"a transport error interrupted the request.","provider_code":null,"section":"vocab"},"fallback":null,"mode":"quick","model":"gpt-6-luna","provider":"openai","result":null,"schema":1,"status":"error","timing":{"first_token_ms":0,"retried":false,"strict_retry":false,"total_ms":0},"usage":{"completion_tokens":3,"prompt_tokens":2}}"#
      + "\n",
    "document":
      #"{"command":"explain","error":null,"fallback":null,"mode":"document","model":"gpt-6-luna","provider":"openai","result":{"decisions":["Approve plan."],"gist":"Document overview.","glossary":[],"parts":[{"heading":"First","plain":"First explanation."},{"heading":"Second","plain":"Second explanation."}],"terms":[{"here":"connections","ipa":"puːl","meaning":"resources","word":"pool"}]},"schema":1,"status":"ok","timing":{"first_token_ms":0,"retried":false,"strict_retry":false,"total_ms":0},"usage":{"completion_tokens":3,"prompt_tokens":2}}"#
      + "\n",
    "quick":
      #"{"command":"explain","error":null,"fallback":null,"mode":"quick","model":"gpt-6-luna","provider":"openai","result":{"command":null,"domain":null,"glossary":[],"plain":"Simple explanation.","terms":[{"here":"connections","ipa":"puːl","meaning":"shared resources","word":"pool"},{"here":"no connections","ipa":null,"meaning":"none","word":"empty"}],"translation":"Translation.","vocab":null},"schema":1,"status":"ok","timing":{"first_token_ms":0,"retried":false,"strict_retry":false,"total_ms":0},"usage":{"completion_tokens":3,"prompt_tokens":2}}"#
      + "\n",
    "sigint":
      #"{"command":"explain","error":{"code":"aborted","http_status":null,"message":"the request was aborted.","provider_code":null},"fallback":null,"mode":"quick","model":"gpt-6-luna","provider":"openai","result":null,"schema":1,"status":"error","timing":{"first_token_ms":null,"retried":false,"strict_retry":false,"total_ms":0},"usage":null}"#
      + "\n",
  ]
}
