import { useMemo, useRef, useState } from 'react'
import { device } from '@hanskristoffer/nitro-device'
import { cn, Pressable } from '@hanskristoffer/nitro-kit'
import {
  dismissKeyboard,
  type HanzioTextFieldView,
  showToast,
  SwitchView,
  TextFieldView,
} from '@hanskristoffer/nitro-ui'
import { Image, ScrollView, Text, View } from '@nucss/nitro-ui'
import { ActionButton } from '~/components/ActionButton'
import { PlayerBadge } from '~/components/PlayerBadge'
import { Display, Hero, Launch, Mascot, modeArt } from '~/components/Arcade'
import { computeLeaderboard } from '~/darts/stats'
import { getPlayerDisplay, PLAYER_AVATAR_COLORS } from '~/darts/playerStorage'
import type {
  AroundTheClockOrder,
  CricketVariant,
  CompletedMatchRecord,
  GameMode,
  MatchConfig,
  Player,
  X01StartScore,
} from '~/darts/types'

export type SetupStep = 'players' | 'mode'

const GAME_MODES = [
  { id: 'x01', title: 'X01', color: '#ffdc37', hint: 'Race down to exactly zero.' },
  { id: 'cricket', title: 'Cricket', color: '#44ebbd', hint: 'Close 15–20 and the bull.' },
  { id: 'count_up', title: 'Count Up', color: '#63dfff', hint: 'Every dart adds to your total.' },
  {
    id: 'around_the_clock',
    title: 'Around the Clock',
    color: '#c1a8ff',
    hint: 'Hit each number in order.',
  },
  { id: 'shanghai', title: 'Shanghai', color: '#ffab63', hint: 'Hit all three beds in one turn.' },
  { id: 'killer', title: 'Killer', color: '#ff7584', hint: 'Win lives and knock rivals out.' },
] as const satisfies readonly { id: GameMode; title: string; color: string; hint: string }[]

export interface PlaySetupScreenProps {
  players: readonly Player[]
  selectedPlayerIds: readonly string[]
  lastSquadIds: readonly string[]
  step: SetupStep
  onChangeStep: (step: SetupStep) => void
  onChangeSelectedPlayers: (ids: string[]) => void
  onAddPlayer: (input: { name: string; nickname?: string; avatarColor: string }) => Player
  onUpdatePlayer: (id: string, patch: { name: string; nickname?: string; avatarColor: string }) => void
  onDeletePlayer: (id: string) => void
  draftConfig: Omit<MatchConfig, 'playerIds'>
  onChangeDraftConfig: (next: Omit<MatchConfig, 'playerIds'>) => void
  onStartMatch: () => void
  matches: readonly CompletedMatchRecord[]
}

function OptionPill({
  label,
  selected,
  onPress,
}: {
  label: string
  selected: boolean
  onPress: () => void
}) {
  return (
    <Pressable
      onPress={() => {
        device.selection()
        onPress()
      }}
      className={cn(
        'flex flex-col flex-1 btn-press rounded-xl border h-11 px-1 items-center justify-center',
        selected ? 'bg-gold border-gold' : 'bg-background border-border'
      )}
    >
      <Text
        numberOfLines={1}
        className={cn('text-sm font-bold', selected ? 'text-background' : 'text-foreground')}
      >
        {label}
      </Text>
    </Pressable>
  )
}

export function PlaySetupScreen({
  players,
  selectedPlayerIds,
  lastSquadIds,
  step,
  onChangeStep,
  onChangeSelectedPlayers,
  onAddPlayer,
  onUpdatePlayer,
  onDeletePlayer,
  draftConfig,
  onChangeDraftConfig,
  onStartMatch,
  matches,
}: PlaySetupScreenProps) {
  const [nameInput, setNameInput] = useState('')
  const [nicknameInput, setNicknameInput] = useState('')
  const defaultColor =
    PLAYER_AVATAR_COLORS.find((color) => !players.some((player) => player.avatarColor === color)) ??
    PLAYER_AVATAR_COLORS[players.length % PLAYER_AVATAR_COLORS.length]
  const [colorInput, setColorInput] = useState<string>(defaultColor)
  const [adding, setAdding] = useState(false)
  const stats = useMemo(
    () =>
      new Map(
        computeLeaderboard(players, matches, 'all').entries.map((entry) => [entry.playerId, entry])
      ),
    [players, matches]
  )
  const [editingPlayerId, setEditingPlayerId] = useState<string | null>(null)
  const [manageMode, setManageMode] = useState(false)

  const nicknameRef = useRef<HanzioTextFieldView | null>(null)

  const playerMap = useMemo(() => {
    const map = new Map<string, Player>()
    for (const p of players) map.set(p.id, p)
    return map
  }, [players])

  const selectedPlayers = useMemo(
    () => selectedPlayerIds.map((id) => playerMap.get(id)).filter((p): p is Player => p !== undefined),
    [selectedPlayerIds, playerMap]
  )

  const validLastSquad = useMemo(
    () => lastSquadIds.filter((id) => playerMap.has(id)),
    [lastSquadIds, playerMap]
  )

  const showLastSquadButton =
    validLastSquad.length > 0 &&
    (validLastSquad.length !== selectedPlayerIds.length ||
      validLastSquad.some((id, idx) => selectedPlayerIds[idx] !== id))

  const togglePlayerSelection = (id: string) => {
    device.selection()
    if (selectedPlayerIds.includes(id)) {
      onChangeSelectedPlayers(selectedPlayerIds.filter((pid) => pid !== id))
    } else {
      onChangeSelectedPlayers([...selectedPlayerIds, id])
    }
  }

  const shuffleSelectedOrder = () => {
    if (selectedPlayerIds.length < 2) return
    device.impact('light')
    const arr = [...selectedPlayerIds]
    for (let i = arr.length - 1; i > 0; i--) {
      const j = Math.floor(Math.random() * (i + 1))
      const tmp = arr[i]!
      arr[i] = arr[j]!
      arr[j] = tmp
    }
    onChangeSelectedPlayers(arr)
  }

  const startEditingPlayer = (player: Player) => {
    setEditingPlayerId(player.id)
    setNameInput(player.name)
    setNicknameInput(player.nickname ?? '')
    setColorInput(player.avatarColor)
  }

  const resetForm = () => {
    dismissKeyboard()
    setAdding(false)
    setManageMode(false)
    setEditingPlayerId(null)
    setNameInput('')
    setNicknameInput('')
    setColorInput(defaultColor)
  }

  const handleSavePlayer = () => {
    const trimmed = nameInput.trim()
    if (!trimmed) {
      showToast({ title: 'Enter a player name', variant: 'danger', durationMs: 2000 })
      return
    }
    if (editingPlayerId) {
      onUpdatePlayer(editingPlayerId, {
        name: trimmed,
        nickname: nicknameInput.trim() || undefined,
        avatarColor: colorInput,
      })
      device.notification('success')
      showToast({ title: 'Player updated', variant: 'success', durationMs: 1800 })
      resetForm()
      return
    }

    const created = onAddPlayer({
      name: trimmed,
      nickname: nicknameInput.trim() || undefined,
      avatarColor: colorInput,
    })
    onChangeSelectedPlayers([...selectedPlayerIds, created.id])
    device.notification('success')
    resetForm()
  }

  const handleDeletePlayer = async (player: Player) => {
    const ok = await device.confirm({
      title: `Remove ${player.nickname || player.name}?`,
      message: 'Past match history stays intact, but they will be removed from the roster.',
      confirmLabel: 'Remove',
      cancelLabel: 'Cancel',
      destructive: true,
    })
    if (!ok) return
    onDeletePlayer(player.id)
    if (editingPlayerId === player.id) resetForm()
  }

  const selectedModeMeta = GAME_MODES.find((m) => m.id === draftConfig.mode) ?? GAME_MODES[0]!

  const editing = editingPlayerId ? playerMap.get(editingPlayerId) : undefined
  const showForm = adding || editing || !players.length
  const onPlayers = step === 'players'

  return (
    <View className="workspace flex flex-row flex-1 min-h-0 h-0 overflow-hidden p-6 gap-6">
      <View className="flex flex-col flex-1 gap-4 min-w-0 min-h-0">
        {onPlayers ? (
          <>
            <Hero
              title="WHO’S IN?"
              subtitle={
                manageMode
                  ? 'Pick a player to edit.'
                  : players.length
                    ? 'Tap a player to join the lineup.'
                    : 'Add your first player.'
              }
            />
            {players.length ? (
              <>
                <View className="flex flex-row items-center gap-3">
                  <Display className="text-[28px] flex-1">PLAYERS</Display>
                  <ActionButton
                    label={manageMode ? 'Done' : 'Edit roster'}
                    variant="ghost"
                    onPress={() => {
                      resetForm()
                      setManageMode(!manageMode)
                    }}
                  />
                  <ActionButton
                    label="+  Add player"
                    variant="cyan"
                    onPress={() => {
                      resetForm()
                      setAdding(true)
                    }}
                  />
                </View>
                <ScrollView className="flex flex-col flex-1 h-0 min-h-0">
                  <View className="flex flex-col gap-3 pb-4">
                    {Array.from({ length: Math.ceil(players.length / 2) }, (_, row) => (
                      <View key={row} className="flex flex-row gap-3">
                        {players.slice(row * 2, row * 2 + 2).map((player) => {
                          const order = selectedPlayerIds.indexOf(player.id)
                          const selected = manageMode ? player.id === editingPlayerId : order >= 0
                          const record = stats.get(player.id)
                          return (
                            <Pressable
                              key={player.id}
                              onPress={() =>
                                manageMode
                                  ? startEditingPlayer(player)
                                  : togglePlayerSelection(player.id)
                              }
                              className={cn(
                                'roster-choice btn-press flex flex-row flex-1 min-w-0 items-center rounded-2xl border-2 px-3 py-4 gap-3',
                                selected ? 'bg-gold-soft border-gold' : 'bg-surface border-surface'
                              )}
                            >
                              <Mascot color={player.avatarColor} size={60} />
                              <View className="flex flex-col flex-1 min-w-0 gap-1">
                                <PlayerBadge player={player} showAvatar={false} highlight={selected} />
                                <Text numberOfLines={1} className="text-muted text-sm">
                                  {record?.matchesPlayed
                                    ? `${record.wins} ${record.wins === 1 ? 'win' : 'wins'}   ·   Best ${record.bestVisit}`
                                    : 'Rookie'}
                                </Text>
                              </View>
                              <View
                                className={cn(
                                  'flex flex-col items-center justify-center rounded-full w-9 h-9',
                                  selected ? 'bg-gold' : 'bg-surface-secondary'
                                )}
                              >
                                <Text
                                  className={cn(
                                    'font-bold',
                                    selected ? 'text-background' : 'text-foreground',
                                    manageMode ? 'text-xs' : 'text-lg'
                                  )}
                                >
                                  {manageMode ? 'Edit' : selected ? String(order + 1) : '+'}
                                </Text>
                              </View>
                            </Pressable>
                          )
                        })}
                        {row * 2 + 1 >= players.length ? <View className="flex-1" /> : null}
                      </View>
                    ))}
                  </View>
                </ScrollView>
              </>
            ) : (
              <View className="flex flex-col items-center justify-center flex-1 gap-3">
                <View className="flex flex-row items-center">
                  {[1, 0, 3].map((i) => (
                    <Mascot key={i} size={i === 0 ? 116 : 88} color={PLAYER_AVATAR_COLORS[i]} />
                  ))}
                </View>
                <Display className="text-[32px]">FIRST ONE TO THE BOARD?</Display>
                <Text className="text-muted text-base">
                  Your players stay on this tablet for the next game.
                </Text>
              </View>
            )}
          </>
        ) : (
          <>
            <View className="flex flex-row items-center justify-between">
              <Display className="text-[44px]">PICK A GAME</Display>
              <ActionButton
                label={`←  Players (${selectedPlayers.length})`}
                onPress={() => onChangeStep('players')}
              />
            </View>
            <ScrollView className="flex flex-col flex-1 h-0 min-h-0">
              <View className="flex flex-col gap-3 pb-3">
                {[0, 2, 4].map((start) => (
                  <View key={start} className="flex flex-row gap-3">
                    {GAME_MODES.slice(start, start + 2).map((mode) => {
                      const selected = draftConfig.mode === mode.id
                      return (
                        <Pressable
                          key={mode.id}
                          onPress={() => {
                            device.selection()
                            onChangeDraftConfig({ ...draftConfig, mode: mode.id })
                          }}
                          className={cn(
                            'mode-choice flex flex-col btn-press flex-1 min-w-0 gap-1 rounded-2xl border-2 p-4 justify-center',
                            selected ? 'bg-arena border-gold' : 'bg-surface border-surface'
                          )}
                        >
                          <View className="flex flex-row items-center justify-between">
                            <Image image={modeArt[mode.id]} layout={{ width: 58, height: 58 }} />
                            {selected ? (
                              <Text className="text-gold font-bold text-sm">✓ Selected</Text>
                            ) : null}
                          </View>
                          <Text
                            numberOfLines={1}
                            color={selected ? '#fffaee' : mode.color}
                            className="display-type text-[26px]"
                          >
                            {mode.title.toUpperCase()}
                          </Text>
                          <Text className={cn('text-sm', selected ? 'text-foreground' : 'text-muted')}>
                            {mode.hint}
                          </Text>
                        </Pressable>
                      )
                    })}
                  </View>
                ))}
              </View>
            </ScrollView>
          </>
        )}
      </View>
      <View className="dock flex flex-col min-h-0 overflow-hidden w-[352px] shrink-0 rounded-3xl bg-surface p-5 gap-4">
        {onPlayers && showForm ? (
          <ScrollView className="flex flex-col flex-1 h-0 min-h-0">
            <View className="flex flex-col gap-3 pb-2">
              <View className="flex flex-row items-center justify-between">
                <Display className="text-[30px]">{editing ? 'EDIT PLAYER' : 'NEW PLAYER'}</Display>
                {players.length ? <ActionButton label="Cancel" size="sm" onPress={resetForm} /> : null}
              </View>
              <View className="flex flex-col gap-1.5">
                <Text numberOfLines={1} className="text-muted text-xs font-semibold uppercase">
                  Name
                </Text>
                <View className="rounded-xl bg-background border border-[#80769e] px-3">
                  <TextFieldView
                    value={nameInput}
                    onChangeText={setNameInput}
                    placeholder="e.g. Hans"
                    autoCapitalize="words"
                    autoCorrect={false}
                    returnKey="next"
                    onSubmit={() => nicknameRef.current?.focus()}
                    fontSize={16}
                    textColor="#fffaee"
                  />
                </View>
              </View>

              {/* Optional Nickname */}
              <View className="flex flex-col gap-1.5">
                <Text numberOfLines={1} className="text-muted text-xs font-semibold uppercase">
                  Nickname (optional)
                </Text>
                <View className="rounded-xl bg-background border border-[#80769e] px-3">
                  <TextFieldView
                    ref={nicknameRef}
                    value={nicknameInput}
                    onChangeText={setNicknameInput}
                    placeholder="e.g. The Sniper"
                    autoCapitalize="words"
                    autoCorrect={false}
                    returnKey="done"
                    onSubmit={handleSavePlayer}
                    fontSize={16}
                    textColor="#fffaee"
                  />
                </View>
              </View>
              <View className="rounded-2xl bg-background px-3 py-2">
                <PlayerBadge
                  size="lg"
                  player={{
                    name: nameInput.trim() || 'Player',
                    nickname: nicknameInput.trim(),
                    avatarColor: colorInput,
                  }}
                />
              </View>
              <Text className="text-muted text-xs font-bold uppercase">Choose a mascot</Text>
              <View className="flex flex-col gap-2">
                {[0, 4].map((start) => (
                  <View key={start} className="flex flex-row gap-2">
                    {PLAYER_AVATAR_COLORS.slice(start, start + 4).map((color) => (
                      <Pressable
                        key={color}
                        accessibilityLabel={`Mascot ${PLAYER_AVATAR_COLORS.indexOf(color) + 1}`}
                        className={cn(
                          'btn-press flex flex-col flex-1 items-center justify-center h-16 border-2 rounded-xl',
                          colorInput === color
                            ? 'bg-gold-soft border-gold'
                            : 'bg-background border-background'
                        )}
                        onPress={() => {
                          device.selection()
                          setColorInput(color)
                        }}
                      >
                        <Mascot color={color} size={48} />
                      </Pressable>
                    ))}
                  </View>
                ))}
              </View>
              <Launch label={editing ? 'SAVE CHANGES' : 'ADD TO LINEUP'} onPress={handleSavePlayer} />
              {editing ? (
                <ActionButton
                  label="Remove player"
                  variant="danger"
                  onPress={() => void handleDeletePlayer(editing)}
                />
              ) : null}
            </View>
          </ScrollView>
        ) : onPlayers ? (
          <>
            <View className="flex flex-row items-center justify-between">
              <Display className="text-[30px]">LINEUP</Display>
              {selectedPlayers.length ? (
                <ActionButton
                  size="sm"
                  label="Clear"
                  variant="ghost"
                  onPress={() => onChangeSelectedPlayers([])}
                />
              ) : null}
            </View>
            <ScrollView className="flex flex-col flex-1 h-0 min-h-0">
              <View className="flex flex-col">
                {selectedPlayers.length ? (
                  selectedPlayers.map((player, index) => (
                    <Pressable
                      key={player.id}
                      onPress={() => togglePlayerSelection(player.id)}
                      className="btn-press flex flex-row gap-2 items-center py-3 border-b border-border"
                    >
                      <Display className="text-[23px] text-lilac w-8">
                        {String(index + 1).padStart(2, '0')}
                      </Display>
                      <PlayerBadge player={player} className="flex-1 min-w-0" />
                      <Text className="text-muted text-xl">×</Text>
                    </Pressable>
                  ))
                ) : (
                  <View className="flex flex-col items-center gap-2 pt-12">
                    <Image image={modeArt.x01} layout={{ width: 102, height: 102 }} />
                    <Display className="text-[24px]">WHO THROWS FIRST?</Display>
                    <Text className="text-muted text-sm">Pick players in throwing order.</Text>
                  </View>
                )}
              </View>
            </ScrollView>
            <View className="flex flex-row gap-2">
              {showLastSquadButton ? (
                <ActionButton
                  className="flex-1"
                  label="Last lineup"
                  onPress={() => onChangeSelectedPlayers(validLastSquad)}
                />
              ) : null}
              {selectedPlayers.length >= 2 ? (
                <ActionButton className="flex-1" label="Shuffle order" onPress={shuffleSelectedOrder} />
              ) : null}
            </View>
            <Launch
              label="PICK A GAME"
              disabled={!selectedPlayers.length}
              onPress={() => {
                device.impact('light')
                onChangeStep('mode')
              }}
            />
          </>
        ) : (
          <>
            <Display className="text-[30px]">{selectedModeMeta.title.toUpperCase() + ' RULES'}</Display>
            <ScrollView className="flex flex-col flex-1 h-0 min-h-0">
              <View className="flex flex-col gap-3 pb-2">
                {/* X01 Settings */}
                {draftConfig.mode === 'x01' ? (
                  <View className="flex flex-col gap-4">
                    <View className="flex flex-col gap-2">
                      <Text numberOfLines={1} className="text-muted text-xs font-semibold uppercase">
                        Starting Score
                      </Text>
                      <View className="flex flex-row gap-2">
                        {([170, 301, 501, 701] as readonly X01StartScore[]).map((score) => (
                          <OptionPill
                            key={score}
                            label={String(score)}
                            selected={draftConfig.x01.startScore === score}
                            onPress={() =>
                              onChangeDraftConfig({
                                ...draftConfig,
                                x01: { ...draftConfig.x01, startScore: score },
                              })
                            }
                          />
                        ))}
                      </View>
                    </View>

                    <View className="flex flex-col gap-2">
                      <Text numberOfLines={1} className="text-muted text-xs font-semibold uppercase">
                        Finish
                      </Text>
                      <View className="flex flex-row gap-2">
                        {(
                          [
                            { id: 'straight', label: 'Straight Out' },
                            { id: 'double', label: 'Double Out' },
                            { id: 'master', label: 'Master Out' },
                          ] as const
                        ).map((opt) => (
                          <OptionPill
                            key={opt.id}
                            label={opt.label}
                            selected={draftConfig.x01.outRule === opt.id}
                            onPress={() =>
                              onChangeDraftConfig({
                                ...draftConfig,
                                x01: { ...draftConfig.x01, outRule: opt.id },
                              })
                            }
                          />
                        ))}
                      </View>
                    </View>

                    <View className="flex flex-col gap-2">
                      <Text numberOfLines={1} className="text-muted text-xs font-semibold uppercase">
                        Start
                      </Text>
                      <View className="flex flex-row gap-2">
                        <OptionPill
                          label="Straight In"
                          selected={draftConfig.x01.inRule === 'straight'}
                          onPress={() =>
                            onChangeDraftConfig({
                              ...draftConfig,
                              x01: { ...draftConfig.x01, inRule: 'straight' },
                            })
                          }
                        />
                        <OptionPill
                          label="Double In"
                          selected={draftConfig.x01.inRule === 'double'}
                          onPress={() =>
                            onChangeDraftConfig({
                              ...draftConfig,
                              x01: { ...draftConfig.x01, inRule: 'double' },
                            })
                          }
                        />
                      </View>
                    </View>

                    <View className="flex flex-col gap-2">
                      <Text numberOfLines={1} className="text-muted text-xs font-semibold uppercase">
                        Legs to win
                      </Text>
                      <View className="flex flex-row gap-2">
                        {[1, 2, 3, 5].map((legs) => (
                          <OptionPill
                            key={legs}
                            label={legs === 1 ? '1 Leg' : `${legs} Legs`}
                            selected={draftConfig.x01.legsToWin === legs}
                            onPress={() =>
                              onChangeDraftConfig({
                                ...draftConfig,
                                x01: { ...draftConfig.x01, legsToWin: legs },
                              })
                            }
                          />
                        ))}
                      </View>
                    </View>

                    <View className="flex flex-row items-center justify-between rounded-xl bg-background border border-border px-3.5 py-2.5">
                      <View className="flex flex-col flex-1 gap-0.5">
                        <Text numberOfLines={1} className="text-foreground text-sm font-semibold">
                          Checkout Hints
                        </Text>
                        <Text className="text-muted text-xs">Show finishes up to 170</Text>
                      </View>
                      <SwitchView
                        value={draftConfig.x01.showCheckoutHints}
                        tintColor="#ffdc37"
                        onValueChange={(v) =>
                          onChangeDraftConfig({
                            ...draftConfig,
                            x01: { ...draftConfig.x01, showCheckoutHints: v },
                          })
                        }
                      />
                    </View>
                  </View>
                ) : null}

                {/* Cricket Settings */}
                {draftConfig.mode === 'cricket' ? (
                  <View className="flex flex-col gap-3">
                    <Text numberOfLines={1} className="text-muted text-xs font-semibold uppercase">
                      Scoring Style
                    </Text>
                    <View className="flex flex-col gap-2">
                      {(
                        [
                          {
                            id: 'standard' as CricketVariant,
                            title: 'Standard Cricket',
                            desc: 'Extra marks on closed numbers add points to YOUR score. Highest score wins.',
                          },
                          {
                            id: 'cut_throat' as CricketVariant,
                            title: 'Cut-Throat',
                            desc: 'Extra marks dump penalty points onto opponents who have not closed yet. Lowest score wins!',
                          },
                          {
                            id: 'no_score' as CricketVariant,
                            title: 'No Score',
                            desc: 'Pure race — first player to close 20 through 15 and Bull wins.',
                          },
                        ] as const
                      ).map((opt) => {
                        const selected = draftConfig.cricket.variant === opt.id
                        return (
                          <Pressable
                            key={opt.id}
                            onPress={() => {
                              device.selection()
                              onChangeDraftConfig({
                                ...draftConfig,
                                cricket: { variant: opt.id },
                              })
                            }}
                            className={cn(
                              'flex flex-col btn-press rounded-xl border p-3 gap-1',
                              selected ? 'bg-gold-soft border-gold' : 'bg-background border-border'
                            )}
                          >
                            <Text
                              numberOfLines={1}
                              className={cn(
                                'text-sm font-bold',
                                selected ? 'text-gold' : 'text-foreground'
                              )}
                            >
                              {opt.title}
                            </Text>
                            <Text className="text-muted text-xs">{opt.desc}</Text>
                          </Pressable>
                        )
                      })}
                    </View>
                  </View>
                ) : null}

                {/* Around the Clock Settings */}
                {draftConfig.mode === 'around_the_clock' ? (
                  <View className="flex flex-col gap-3.5">
                    <View className="flex flex-col gap-2">
                      <Text numberOfLines={1} className="text-muted text-xs font-semibold uppercase">
                        Target Order
                      </Text>
                      <View className="flex flex-row gap-2">
                        {(
                          [
                            { id: 'ascending' as AroundTheClockOrder, label: '1 → 20' },
                            { id: 'descending' as AroundTheClockOrder, label: '20 → 1' },
                            { id: 'random' as AroundTheClockOrder, label: 'Random' },
                          ] as const
                        ).map((opt) => (
                          <OptionPill
                            key={opt.id}
                            label={opt.label}
                            selected={draftConfig.aroundTheClock.order === opt.id}
                            onPress={() =>
                              onChangeDraftConfig({
                                ...draftConfig,
                                aroundTheClock: {
                                  ...draftConfig.aroundTheClock,
                                  order: opt.id,
                                },
                              })
                            }
                          />
                        ))}
                      </View>
                    </View>

                    <View className="flex flex-row items-center justify-between rounded-xl bg-background border border-border px-3.5 py-2.5">
                      <View className="flex flex-col flex-1 gap-0.5">
                        <Text numberOfLines={1} className="text-foreground text-sm font-semibold">
                          Doubles & Trebles Skip
                        </Text>
                        <Text className="text-muted text-xs">
                          Double advances +2, Treble advances +3
                        </Text>
                      </View>
                      <SwitchView
                        value={draftConfig.aroundTheClock.skipMultipliers}
                        tintColor="#ffdc37"
                        onValueChange={(v) =>
                          onChangeDraftConfig({
                            ...draftConfig,
                            aroundTheClock: {
                              ...draftConfig.aroundTheClock,
                              skipMultipliers: v,
                            },
                          })
                        }
                      />
                    </View>

                    <View className="flex flex-row items-center justify-between rounded-xl bg-background border border-border px-3.5 py-2.5">
                      <View className="flex flex-col flex-1 gap-0.5">
                        <Text numberOfLines={1} className="text-foreground text-sm font-semibold">
                          Finish on Bullseye
                        </Text>
                        <Text className="text-muted text-xs">
                          Require Bull or DBull as the final target
                        </Text>
                      </View>
                      <SwitchView
                        value={draftConfig.aroundTheClock.includeBull}
                        tintColor="#ffdc37"
                        onValueChange={(v) =>
                          onChangeDraftConfig({
                            ...draftConfig,
                            aroundTheClock: {
                              ...draftConfig.aroundTheClock,
                              includeBull: v,
                            },
                          })
                        }
                      />
                    </View>
                  </View>
                ) : null}

                {/* Shanghai Settings */}
                {draftConfig.mode === 'shanghai' ? (
                  <View className="flex flex-col gap-3">
                    <Text numberOfLines={1} className="text-muted text-xs font-semibold uppercase">
                      Number of Rounds
                    </Text>
                    <View className="flex flex-row gap-2">
                      <OptionPill
                        label="7 Rounds (Fast)"
                        selected={draftConfig.shanghai.rounds === 7}
                        onPress={() =>
                          onChangeDraftConfig({
                            ...draftConfig,
                            shanghai: { rounds: 7 },
                          })
                        }
                      />
                      <OptionPill
                        label="20 Rounds (Full)"
                        selected={draftConfig.shanghai.rounds === 20}
                        onPress={() =>
                          onChangeDraftConfig({
                            ...draftConfig,
                            shanghai: { rounds: 20 },
                          })
                        }
                      />
                    </View>
                    <View className="rounded-xl bg-background border border-border p-3">
                      <Text className="text-muted text-xs">
                        In Round N, only number N scores. Hit Single + Double + Treble of N in the same
                        turn for an instant Shanghai victory!
                      </Text>
                    </View>
                  </View>
                ) : null}

                {/* Killer Settings */}
                {draftConfig.mode === 'killer' ? (
                  <View className="flex flex-col gap-3">
                    <Text numberOfLines={1} className="text-muted text-xs font-semibold uppercase">
                      Lives to Unlock Killer
                    </Text>
                    <View className="flex flex-row gap-2">
                      <OptionPill
                        label="3 Lives (Quick)"
                        selected={draftConfig.killer.lives === 3}
                        onPress={() =>
                          onChangeDraftConfig({
                            ...draftConfig,
                            killer: { lives: 3 },
                          })
                        }
                      />
                      <OptionPill
                        label="5 Lives (Extended)"
                        selected={draftConfig.killer.lives === 5}
                        onPress={() =>
                          onChangeDraftConfig({
                            ...draftConfig,
                            killer: { lives: 5 },
                          })
                        }
                      />
                    </View>
                    <View className="rounded-xl bg-background border border-border p-3">
                      <Text className="text-muted text-xs">
                        Every player gets a random number (1–20) and starts with 1 life. Hit your number
                        to reach full lives and become a Killer, then hit rivals&apos; numbers to
                        eliminate them!
                      </Text>
                    </View>
                  </View>
                ) : null}

                {/* Count Up Settings */}
                {draftConfig.mode === 'count_up' ? (
                  <View className="flex flex-col gap-3">
                    <Text numberOfLines={1} className="text-muted text-xs font-semibold uppercase">
                      Match Length
                    </Text>
                    <View className="flex flex-row gap-2">
                      {([5, 8, 10] as const).map((rounds) => (
                        <OptionPill
                          key={rounds}
                          label={`${rounds} Rounds`}
                          selected={draftConfig.countUp.rounds === rounds}
                          onPress={() =>
                            onChangeDraftConfig({
                              ...draftConfig,
                              countUp: { rounds },
                            })
                          }
                        />
                      ))}
                    </View>
                    <View className="rounded-xl bg-background border border-border p-3">
                      <Text className="text-muted text-xs">
                        No busts, no math — just throw and rack up points. Highest score after{' '}
                        {draftConfig.countUp.rounds} rounds wins!
                      </Text>
                    </View>
                  </View>
                ) : null}

                <Text className="text-muted text-sm">
                  {selectedPlayers.map((player) => getPlayerDisplay(player).primary).join('   →   ')}
                </Text>
              </View>
            </ScrollView>
            <Launch
              label="START MATCH"
              disabled={!selectedPlayers.length}
              onPress={() => {
                device.notification('success')
                onStartMatch()
              }}
            />
          </>
        )}
      </View>
    </View>
  )
}
