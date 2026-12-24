<script lang="ts" module>
  import type { Element } from '../../components/UiFragment.svelte'

  export interface ExtensionCard {
    identifier: string
    title: string
    content: Element | null
  }
</script>

<script lang="ts">
  import { Alert, Card, EmptyState, Page, PageHeader, SecondaryText } from '../../design-system'
  import UiFragment from '../../components/UiFragment.svelte'

  let { cards, failed = false }: { cards: ExtensionCard[] | false | null; failed?: boolean } = $props()
</script>

<Page width="narrow">
  {#snippet header()}
    <PageHeader title="Settings" />
  {/snippet}

  {#if failed}
    <Alert tone="warning">The Extension settings could not be loaded.</Alert>
  {:else if !cards}
    <SecondaryText>Loading…</SecondaryText>
  {:else if cards.length === 0}
    <EmptyState title="No Extension settings" />
  {:else}
    {#each cards as card (card.identifier)}
      <Card title={card.title} data-extension={card.identifier}>
        {#if card.content}
          <UiFragment fragment={card.content} />
        {:else}
          <Alert tone="warning">This Extension's settings could not be shown</Alert>
        {/if}
      </Card>
    {/each}
  {/if}
</Page>
