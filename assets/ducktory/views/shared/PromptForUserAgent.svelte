<script lang="ts">
  let { opening, prompt }: { opening: string; prompt: string } = $props()
</script>

<p>{opening} with your everyday AI tool (ChatGPT, Claude, etc...). Here's a prompt for it:</p>
<pre class="mt-4 rounded-lg border-2 border-sand-200 bg-card p-4 text-left font-mono text-sm whitespace-pre-wrap text-foreground wrap-break-word">{prompt}</pre>
