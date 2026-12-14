<script lang="ts">
  import { CheckIcon, CopyIcon } from '@lucide/svelte'
  import Button from '../../atoms/button/Button.svelte'
  import { surfaceClasses } from '../../atoms/surface/roles'
  import { cn } from '../../utils'

  interface Props {
    text: string
    class?: string
  }

  let { text, class: className }: Props = $props()

  let outcome = $state<'copied' | 'failed' | null>(null)
  let timer: ReturnType<typeof setTimeout> | undefined

  async function copy() {
    clearTimeout(timer)
    outcome = null
    try {
      await navigator.clipboard.writeText(text)
      outcome = 'copied'
    } catch {
      outcome = 'failed'
    }
    timer = setTimeout(() => (outcome = null), 3000)
  }
</script>

<div data-slot="code-block" class={cn('relative text-left', className)}>
  <pre class={cn('p-4 pr-14 font-mono text-sm whitespace-pre-wrap text-foreground wrap-break-word', surfaceClasses.inset)}>{text}</pre>
  <Button variant="ghost" size="icon-sm" class="absolute top-2.5 right-2.5" aria-label="Copy to clipboard" onclick={copy}>
    {#if outcome === 'copied'}<CheckIcon aria-hidden="true" />{:else}<CopyIcon aria-hidden="true" />{/if}
  </Button>
  <span aria-live="polite" class={outcome === 'failed' ? 'text-caption text-destructive' : 'sr-only'}>
    {outcome === 'copied' ? 'Copied' : outcome === 'failed' ? 'Could not copy. Select the text and copy it.' : ''}
  </span>
</div>
