<script lang="ts">
  import type { Snippet } from 'svelte'
  import Alert, { type AlertTone } from '../../molecules/alert/Alert.svelte'

  interface Props {
    tone?: AlertTone
    title?: string
    children?: Snippet
  }

  let { tone, title, children }: Props = $props()
</script>

<div class="fixed bottom-4 left-4 z-50 max-w-sm">
  <Alert {tone} {title}>{@render children?.()}</Alert>
</div>
