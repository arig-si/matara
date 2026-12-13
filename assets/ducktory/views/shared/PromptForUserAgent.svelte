<script lang="ts">
  import { CodeBlock } from '../../design-system'

  let { opening, prompt }: { opening: string; prompt: string } = $props()
</script>

<p>{opening} with your everyday AI tool (ChatGPT, Claude, etc...). Here's a prompt for it:</p>
<CodeBlock class="mt-4">{prompt}</CodeBlock>
