<script lang="ts">
  import { onMount, tick, type Snippet } from 'svelte'
  import type { HTMLFormAttributes } from 'svelte/elements'
  import { FieldSet } from '../../design-system'

  interface Props extends Omit<HTMLFormAttributes, 'method' | 'action'> {
    action: string
    method?: 'post' | 'put' | 'patch' | 'delete'
    submitNow?: boolean
    element?: HTMLFormElement
    children?: Snippet
  }

  let { action, method = 'post', submitNow = false, element = $bindable(), children, ...rest }: Props = $props()

  let token = $state('')

  onMount(() => {
    token = document.querySelector("meta[name='csrf-token']")?.getAttribute('content') ?? ''
  })

  $effect(() => {
    if (token) tick().then(() => element?.querySelector<HTMLElement>('[autofocus]')?.focus())
  })

  $effect(() => {
    if (submitNow && token) element?.submit()
  })
</script>

<form bind:this={element} {action} method="post" {...rest}>
  <input type="hidden" name="_csrf_token" value={token} />
  {#if method !== 'post'}<input type="hidden" name="_method" value={method} />{/if}
  <FieldSet disabled={!token}>{@render children?.()}</FieldSet>
</form>
