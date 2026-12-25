<script lang="ts" module>
  import type { Element } from '../../components/UiFragment.svelte'

  export interface ExtensionRow {
    identifier: string
    title: string
    state: 'off' | 'loading' | 'not_connected' | 'on'
    card: { content: Element | null } | null
  }
</script>

<script lang="ts">
  import { Alert, Badge, BlockStack, Card, DuckLoader, EmptyState, Page, PageHeader, Switch } from '../../design-system'
  import UiFragment from '../../components/UiFragment.svelte'

  interface Props {
    extensions: ExtensionRow[]
    editable: boolean
    onSetEnabled: (identifier: string, enabled: boolean) => void
  }

  let { extensions, editable, onSetEnabled }: Props = $props()
</script>

<Page>
  {#snippet header()}
    <PageHeader title="Settings" />
  {/snippet}

  {#if extensions.length === 0}
    <EmptyState title="No Extensions" />
  {:else}
    <BlockStack gap="small">
      {#each extensions as { identifier, title, state, card } (identifier)}
        {@const open = state === 'on' && card}
        <Card {title} class={open ? 'pt-3' : 'py-3'} data-extension={identifier}>
          {#snippet marks()}
            {#if state === 'not_connected'}<Badge variant="warning">Not connected</Badge>{/if}
          {/snippet}
          {#snippet actions()}
            {#if state === 'loading'}<DuckLoader size={32} label="Connecting" class="-my-0.5" />{/if}
            <Switch
              aria-label={title}
              checked={state !== 'off'}
              disabled={!editable}
              onCheckedChange={(enabled: boolean) => onSetEnabled(identifier, enabled)}
            />
          {/snippet}
          {#if open}
            {#if card.content}
              <UiFragment fragment={card.content} />
            {:else}
              <Alert tone="warning">This Extension's settings could not be shown</Alert>
            {/if}
          {/if}
        </Card>
      {/each}
    </BlockStack>
  {/if}
</Page>
