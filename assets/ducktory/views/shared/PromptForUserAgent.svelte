<script lang="ts">
  import { BlockStack, CodeBlock } from '../../design-system'

  let { opening, prompt }: { opening: string; prompt: string } = $props()
</script>

<BlockStack gap="large">
  <p>{opening} with your everyday AI tool (ChatGPT, Claude, etc...). Here's a prompt for it:</p>
  <CodeBlock text={prompt} />
</BlockStack>
