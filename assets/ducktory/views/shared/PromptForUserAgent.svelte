<script lang="ts">
  let { task }: { task: string } = $props()

  const prompt =
    'Help me build my first ducktory.ai floor. Read about Ducktory at `https://ducktory.ai/llms.txt`. Use your memory and knowledge about me to guide me through the process.'
</script>

<p>{task} with your everyday AI tool (ChatGPT, Claude, etc...). Here's a prompt for it:</p>
<pre class="mt-4 rounded-lg border-2 border-sand-200 bg-card p-4 text-left font-mono text-sm whitespace-pre-wrap text-foreground wrap-break-word">{prompt}</pre>
