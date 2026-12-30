import { Plugin } from "@opencode/plugin"

// OpenCode V2 policies filter whole providers, not models within a gateway like
// OpenRouter, and models.<id>.disabled only accepts exact IDs. Filtering here
// applies to dynamically discovered catalogs across every provider.
const BLOCKED_AUTHOR_PREFIXES = [
  "baidu/",
  "bytedance/",
  "bytedance-seed/",
  "deepseek/",
  "inclusionai/",
  "minimax/",
  "moonshotai/",
  "nex-agi/",
  "openrouter/",
  "qwen/",
  "stepfun/",
  "tencent/",
  "xiaomi/",
  "z-ai/",
]

const BLOCKED_MODEL_RE =
  /(?:^|[/._:~-])(?:deepseek|qwen\d*|qwq|kimi|moonshot|glm|chatglm|minimax|ernie|doubao|hunyuan|hy4|stepfun|step-\d|mimo|baichuan|internlm|yi-\d|ling-?\d|lingsante)(?:$|[/._:-])/i

function isBlockedModel(modelId) {
  const normalized = modelId.toLowerCase().replace(/^~/, "")
  if (BLOCKED_AUTHOR_PREFIXES.some((prefix) => normalized.startsWith(prefix))) {
    return true
  }
  return BLOCKED_MODEL_RE.test(normalized)
}

export default Plugin.define({
  id: "local.block-models",
  async setup(ctx) {
    await ctx.model.transform((editor) => {
      editor
        .list()
        .filter((model) => isBlockedModel(model.id))
        .forEach((model) => {
          editor.remove(model.providerID, model.id)
        })
    })
  },
})
