<script lang="ts">
  import Settings, { type ExtensionCard } from './Settings.svelte'

  let { cards, failed }: { cards: ExtensionCard[] | false | null; failed: boolean } = $props()
</script>

<Settings {cards} {failed} />
