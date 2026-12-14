import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import FSChunkStore from 'fs-chunk-store'
import WebTorrent from 'webtorrent'

function safeTorrentPathSegment(segment) {
  const cleaned = String(segment).replace(/[\u0000-\u001f\\/]/g, '_')
  if (!cleaned) return '_'
  if (/^\.+$/.test(cleaned)) return '_'.repeat(cleaned.length)
  return cleaned
}

function safeTorrentPath(filePath, fallback) {
  const parts = String(filePath || fallback)
    .split(/[\\/]+/)
    .filter(part => part.length > 0)
    .map(safeTorrentPathSegment)
  return parts.length > 0 ? parts.join(path.sep) : fallback
}

const shadowRoots = new Set()

function cleanupShadowRoots() {
  for (const root of shadowRoots) {
    try { fs.rmSync(root, { recursive: true, force: true }) } catch {}
  }
}

process.on('exit', cleanupShadowRoots)
for (const signal of ['SIGINT', 'SIGTERM']) {
  process.on(signal, () => {
    cleanupShadowRoots()
    process.exit(signal === 'SIGINT' ? 130 : 143)
  })
}

function writeFileAt(filePath, offset, buffer) {
  fs.mkdirSync(path.dirname(filePath), { recursive: true })
  const fd = fs.openSync(filePath, fs.existsSync(filePath) ? 'r+' : 'w')
  try {
    let written = 0
    while (written < buffer.length) {
      written += fs.writeSync(fd, buffer, written, buffer.length - written, offset + written)
    }
  } finally {
    fs.closeSync(fd)
  }
}

function readFileAt(filePath, offset, length, output = null, outputOffset = 0) {
  const fd = fs.openSync(filePath, 'r')
  try {
    const buffer = output || Buffer.alloc(length)
    const bytesRead = fs.readSync(fd, buffer, outputOffset, length, offset)
    if (bytesRead !== length) throw new Error(`short read: ${bytesRead}/${length}`)
    return buffer
  } finally {
    fs.closeSync(fd)
  }
}

class SafeFSChunkStore extends FSChunkStore {
  constructor(chunkLength, options = {}) {
    const root = path.resolve(options.path || '.')
    const files = options.files?.map((file, index) => {
      const relativePath = safeTorrentPath(file.path, `file-${index}`)
      const resolved = path.resolve(root, relativePath)
      const contained = resolved === root || resolved.startsWith(root + path.sep)
      return {
        path: contained ? relativePath : `blocked-${index}`,
        length: file.length,
        offset: file.offset,
        index
      }
    })
    super(chunkLength, { ...options, files })
    this.shadowRoot = null
    this.files.forEach((file, index) => {
      file.index = index
      file.protectedPreexisting = hasSelection && !selectedIndexes.has(index) && fs.existsSync(file.path)
      file.shadowPath = null
    })
  }

  protectedTargets(index) {
    return (this.chunkMap[index] || []).filter(target => target.file.protectedPreexisting)
  }

  activateShadow(file) {
    if (file.shadowPath) return file.shadowPath
    if (!this.shadowRoot) {
      this.shadowRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'swiftload-shadow-'))
      shadowRoots.add(this.shadowRoot)
    }
    const target = path.join(this.shadowRoot, `file-${file.index}`)
    fs.mkdirSync(path.dirname(target), { recursive: true })
    const fd = fs.openSync(target, 'w')
    fs.closeSync(fd)
    file.shadowPath = target
    file.shadowRanges = []
    return target
  }

  addShadowRange(file, start, end) {
    if (end <= start) return
    const ranges = file.shadowRanges || []
    const overlapping = ranges.filter(range => range.start <= end && range.end >= start)
    const mergedStart = Math.min(start, ...overlapping.map(range => range.start))
    const mergedEnd = Math.max(end, ...overlapping.map(range => range.end))
    file.shadowRanges = ranges
      .filter(range => !(range.start <= end && range.end >= start))
      .concat([{ start: mergedStart, end: mergedEnd }])
      .sort((a, b) => a.start - b.start)
  }

  writeTarget(target, buffer) {
    const file = target.file
    if (file.protectedPreexisting) {
      writeFileAt(this.activateShadow(file), target.offset, buffer)
      this.addShadowRange(file, target.offset, target.offset + buffer.length)
    } else {
      writeFileAt(file.path, target.offset, buffer)
    }
  }

  readProtectedTarget(file, offset, length) {
    if (!file.shadowPath || !file.shadowRanges?.length) {
      return readFileAt(file.path, offset, length)
    }
    const end = offset + length
    const output = Buffer.alloc(length)
    let cursor = offset
    while (cursor < end) {
      const covering = file.shadowRanges.find(range => range.start <= cursor && range.end > cursor)
      if (covering) {
        const amount = Math.min(covering.end, end) - cursor
        readFileAt(file.shadowPath, cursor, amount, output, cursor - offset)
        cursor += amount
      } else {
        const nextShadowStart = file.shadowRanges
          .filter(range => range.start > cursor && range.start < end)
          .reduce((minimum, range) => Math.min(minimum, range.start), end)
        const amount = nextShadowStart - cursor
        readFileAt(file.path, cursor, amount, output, cursor - offset)
        cursor += amount
      }
    }
    return output
  }

  readTarget(target, offset, length) {
    const file = target.file
    if (file.protectedPreexisting) return this.readProtectedTarget(file, offset, length)
    return readFileAt(file.path, offset, length)
  }

  put(index, buf, cb) {
    if (typeof cb !== 'function') cb = () => {}
    const targets = this.chunkMap[index]
    if (!targets || this.protectedTargets(index).length === 0) {
      return super.put(index, buf, cb)
    }
    const isLastChunk = index === this.lastChunkIndex
    const expectedLength = isLastChunk ? this.lastChunkLength : this.chunkLength
    if (buf.length !== expectedLength) {
      return queueMicrotask(() => cb(new Error('Chunk length must be ' + expectedLength)))
    }
    try {
      for (const target of targets) {
        const data = targets.length === 1 ? buf : buf.subarray(target.from, target.to)
        this.writeTarget(target, data)
      }
      queueMicrotask(() => cb(null))
    } catch (error) {
      queueMicrotask(() => cb(error))
    }
  }

  get(index, opts, cb) {
    if (typeof opts === 'function') return this.get(index, null, opts)
    const originalTargets = this.chunkMap[index]
    if (!originalTargets || this.protectedTargets(index).length === 0) {
      return super.get(index, opts, cb)
    }
    const chunkLength = index === this.lastChunkIndex ? this.lastChunkLength : this.chunkLength
    const rangeFrom = (opts && opts.offset) || 0
    const rangeTo = (opts && opts.length) ? rangeFrom + opts.length : chunkLength
    if (rangeFrom < 0 || rangeTo > chunkLength) {
      return queueMicrotask(() => cb(new Error('Invalid offset and/or length')))
    }
    if (rangeFrom === rangeTo) return queueMicrotask(() => cb(null, new Uint8Array(0)))
    const targets = originalTargets.filter(target => {
      if (!opts) return true
      return target.to > rangeFrom && target.from < rangeTo
    })
    if (targets.length === 0) {
      return queueMicrotask(() => cb(new Error('no files matching the requested range')))
    }
    try {
      const buffers = targets.map(target => {
        let from = target.from
        let to = target.to
        let offset = target.offset
        if (opts) {
          if (to > rangeTo) to = rangeTo
          if (from < rangeFrom) {
            offset += (rangeFrom - from)
            from = rangeFrom
          }
        }
        return this.readTarget(target, offset, to - from)
      })
      queueMicrotask(() => cb(null, Buffer.concat(buffers)))
    } catch (error) {
      queueMicrotask(() => cb(error))
    }
  }
}

const [
  torrentId,
  outputDirectory,
  selectedArgument = '',
  downloadLimitArgument = '0',
  seedMinutesArgument = '0',
  sequentialArgument = '1',
  trackersArgument = '',
  torrentPortArgument = '0',
  dhtPortArgument = '0',
  upnpArgument = '1',
  natPmpArgument = '1',
  maxConnectionsArgument = '55',
  preferredPlaybackIndexArgument = '-1'
] = process.argv.slice(2)

if (!torrentId || !outputDirectory) {
  console.error('usage: node helper.mjs <torrent-id> <output-directory> [selected-indexes] [download-limit] [seed-minutes] [sequential] [trackers] [torrent-port] [dht-port] [upnp] [nat-pmp] [max-connections] [preferred-playback-index]')
  process.exit(2)
}

const selectedIndexes = new Set(
  selectedArgument
    .split(',')
    .map(value => Number(value.trim()))
    .filter(value => Number.isInteger(value) && value >= 0)
)
const hasSelection = selectedArgument.trim().length > 0
const downloadLimit = Number(downloadLimitArgument)
const seedMinutes = Math.max(0, Number(seedMinutesArgument) || 0)
const sequentialDownloads = sequentialArgument !== '0'
const parsedPreferredPlaybackIndex = Number(preferredPlaybackIndexArgument)
const preferredPlaybackIndex = Number.isFinite(parsedPreferredPlaybackIndex) ? Math.floor(parsedPreferredPlaybackIndex) : -1
const extraTrackers = trackersArgument
  .split('\n')
  .map(value => value.trim())
  .filter(Boolean)
const clientOptions = {
  torrentPort: Math.max(0, Math.min(65535, Number(torrentPortArgument) || 0)),
  dhtPort: Math.max(0, Math.min(65535, Number(dhtPortArgument) || 0)),
  natUpnp: upnpArgument !== '0',
  natPmp: natPmpArgument !== '0',
  maxConns: Math.max(1, Math.min(500, Number(maxConnectionsArgument) || 55))
}
if (Number.isFinite(downloadLimit) && downloadLimit > 0) {
  clientOptions.downloadLimit = Math.floor(downloadLimit)
}

const client = new WebTorrent(clientOptions)

let stdinBuffer = ''
process.stdin.setEncoding('utf8')
process.stdin.on('data', chunk => {
  stdinBuffer += chunk
  let newlineIndex = stdinBuffer.indexOf('\n')
  while (newlineIndex !== -1) {
    const line = stdinBuffer.slice(0, newlineIndex).trim()
    stdinBuffer = stdinBuffer.slice(newlineIndex + 1)
    newlineIndex = stdinBuffer.indexOf('\n')
    if (!line) continue
    try {
      const command = JSON.parse(line)
      if (command.type === 'setDownloadLimit') {
        const rate = Number(command.rate)
        client.throttleDownload(Number.isFinite(rate) && rate > 0 ? rate : -1)
      }
    } catch {
      // Ignore malformed control input.
    }
  }
})

let finished = false
let progressTimer = null

function log(payload) {
  console.log(JSON.stringify(payload))
}

function fail(error) {
  log({ type: 'error', message: String(error?.message || error) })
  process.exit(2)
}

client.on('error', fail)

const addOptions = { path: outputDirectory, deselect: true, store: SafeFSChunkStore }
if (extraTrackers.length > 0) addOptions.announce = extraTrackers
const torrent = client.add(torrentId, addOptions)
torrent.on('error', fail)

function isMediaFile(name) {
  return /\.(mp4|m4v|mov|mkv|avi|webm|mpg|mpeg|mp3|m4a|aac|flac|wav|ogg|opus)$/i.test(name)
}

torrent.on('ready', () => {
  const selectedFiles = torrent.files.filter((_, index) => !hasSelection || selectedIndexes.has(index))
  const activeFiles = selectedFiles.length > 0 ? selectedFiles : torrent.files
  const selectedTotal = activeFiles.reduce((total, file) => total + file.length, 0)

  torrent.files.forEach((file, index) => {
    if (hasSelection && !selectedIndexes.has(index)) file.deselect()
  })

  const finalPath = path.join(outputDirectory, safeTorrentPath(torrent.name, 'torrent-download'))
  log({ type: 'finalPath', path: finalPath })

  const playbackFile = activeFiles
    .filter(file => isMediaFile(file.name))
    .sort((a, b) => {
      const aPreferred = torrent.files.indexOf(a) === preferredPlaybackIndex ? 1 : 0
      const bPreferred = torrent.files.indexOf(b) === preferredPlaybackIndex ? 1 : 0
      if (aPreferred !== bPreferred) return bPreferred - aPreferred
      return b.length - a.length
    })[0] || activeFiles[0]
  const sequentialPlayback = sequentialDownloads && playbackFile &&
    isMediaFile(playbackFile.name) &&
    playbackFile.length > torrent.pieceLength * 8

  activeFiles.forEach(file => {
    if (!sequentialPlayback || file !== playbackFile) file.select()
  })

  let selectionFrom = null
  let selectionTo = null
  let boostFrom = null
  let boostTo = null
  let nextPiece = sequentialPlayback ? playbackFile._startPiece : 0
  const minimumSequentialWindowPieces = 64

  function sequentialWindowPieces() {
    const piecesForTwoSeconds = Math.ceil(Math.max(1, torrent.downloadSpeed) * 2 / torrent.pieceLength)
    return Math.max(minimumSequentialWindowPieces, piecesForTwoSeconds)
  }

  let playbackBoostFrom = null
  let playbackBoostTo = null
  let playbackNextPiece = null
  let activeStreamingIterators = 0

  function clearPlaybackBoost() {
    if (playbackBoostFrom !== null) torrent._deselect(playbackBoostFrom, playbackBoostTo, true)
    playbackBoostFrom = null
    playbackBoostTo = null
    playbackNextPiece = null
  }

  function playbackWindowPieces() {
    const piecesForEightSeconds = Math.ceil(Math.max(1, torrent.downloadSpeed) * 8 / torrent.pieceLength)
    return Math.max(32, Math.min(96, piecesForEightSeconds))
  }

  function updatePlaybackBoost() {
    if (!sequentialPlayback || playbackNextPiece === null) return
    const endPiece = playbackFile._endPiece
    while (playbackNextPiece <= endPiece && torrent.bitfield.get(playbackNextPiece)) {
      playbackNextPiece += 1
    }
    if (playbackNextPiece > endPiece) {
      clearPlaybackBoost()
      return
    }
    const to = Math.min(playbackNextPiece + playbackWindowPieces() - 1, endPiece)
    if (playbackBoostFrom !== playbackNextPiece || playbackBoostTo !== to) {
      if (playbackBoostFrom !== null) torrent._deselect(playbackBoostFrom, playbackBoostTo, true)
      torrent._select(playbackNextPiece, to, 30, null, true)
      torrent.critical(playbackNextPiece, to)
      playbackBoostFrom = playbackNextPiece
      playbackBoostTo = to
    }
  }

  function neutralizeIteratorSelection(iterator) {
    if (!iterator || iterator.__swiftLoadSelectionNeutralized) return
    const start = iterator._startPiece
    const end = iterator._endPiece
    if (!Number.isInteger(start) || !Number.isInteger(end) || start < 0 || end < start) return
    iterator.__swiftLoadSelectionNeutralized = true
    torrent._deselect(start, end, true)
  }

  function noteStreamingRequest(event) {
    if (!sequentialPlayback) return
    neutralizeIteratorSelection(event?.iterator)
    if (event?.iterator?.once) {
      activeStreamingIterators += 1
      event.iterator.once('return', () => {
        activeStreamingIterators = Math.max(0, activeStreamingIterators - 1)
        if (activeStreamingIterators === 0) clearPlaybackBoost()
      })
    }
    const rangeHeader = event?.req?.headers?.range
    const match = /^bytes=(\d+)-/i.exec(rangeHeader || '')
    const startByte = match ? Number(match[1]) : 0
    if (!Number.isFinite(startByte)) return
    const piece = Math.floor((startByte + playbackFile.offset) / torrent.pieceLength)
    if (piece <= nextPiece + 4) return
    if (playbackNextPiece !== null && playbackBoostFrom !== null &&
      piece >= playbackNextPiece && piece <= playbackBoostTo + 1) return
    playbackNextPiece = Math.min(piece, playbackFile._endPiece)
    updatePlaybackBoost()
  }

  playbackFile?.on?.('iterator', noteStreamingRequest)

  let stuckPiece = null
  let stuckMissing = null
  let stuckSeconds = 0

  function cancelPieceRequests(pieceIndex) {
    for (const wire of torrent.wires) {
      for (const request of [...wire.requests]) {
        if (request.piece === pieceIndex) {
          wire.cancel(request.piece, request.offset, request.length)
        }
      }
    }
  }

  function cancelFarRequests() {
    if (!sequentialPlayback) return
    const backgroundWindow = playbackBoostFrom === null ? sequentialWindowPieces() + 1 : -1
    const maxPiece = Math.min(nextPiece + backgroundWindow, playbackFile._endPiece)
    for (const wire of torrent.wires) {
      for (const request of [...wire.requests]) {
        const inPlaybackBoost = playbackBoostFrom !== null &&
          request.piece >= playbackBoostFrom && request.piece <= playbackBoostTo + 9
        if (request.piece > maxPiece && !inPlaybackBoost) {
          wire.cancel(request.piece, request.offset, request.length)
        }
      }
    }
  }

  let playbackStuckPiece = null
  let playbackStuckMissing = null
  let playbackStuckSeconds = 0

  function rescuePlaybackStuckPiece() {
    if (playbackNextPiece === null || playbackNextPiece > playbackFile._endPiece) return
    const piece = torrent.pieces[playbackNextPiece]
    if (!piece || torrent.bitfield.get(playbackNextPiece)) {
      playbackStuckPiece = null
      playbackStuckMissing = null
      playbackStuckSeconds = 0
      return
    }

    if (playbackStuckPiece !== playbackNextPiece || playbackStuckMissing === null) {
      playbackStuckPiece = playbackNextPiece
      playbackStuckMissing = piece.missing
      playbackStuckSeconds = 0
      return
    }
    if (piece.missing < playbackStuckMissing) {
      playbackStuckMissing = piece.missing
      playbackStuckSeconds = 0
      return
    }

    playbackStuckSeconds += 0.25
    if (playbackStuckSeconds < 8) return

    log({ type: 'playbackWatchdog', piece: playbackNextPiece, missing: piece.missing })
    cancelPieceRequests(playbackNextPiece)
    torrent.critical(playbackNextPiece, Math.min(playbackNextPiece + 2, playbackFile._endPiece))
    playbackStuckSeconds = 0
  }

  function rescueStuckPiece() {
    if (!sequentialPlayback || nextPiece > playbackFile._endPiece || playbackBoostFrom !== null) return
    const piece = torrent.pieces[nextPiece]
    if (!piece || torrent.bitfield.get(nextPiece)) {
      stuckPiece = null
      stuckMissing = null
      stuckSeconds = 0
      return
    }

    if (stuckPiece !== nextPiece || stuckMissing === null || piece.missing < stuckMissing) {
      stuckPiece = nextPiece
      stuckMissing = piece.missing
      stuckSeconds = 0
      return
    }

    stuckSeconds += 0.25
    if (stuckSeconds < 8) return

    log({ type: 'watchdog', piece: nextPiece, missing: piece.missing })
    cancelPieceRequests(nextPiece)
    torrent._select(nextPiece, Math.min(nextPiece + 1, playbackFile._endPiece), 20, null, true)
    torrent.critical(nextPiece, Math.min(nextPiece + 1, playbackFile._endPiece))
    stuckSeconds = 0
  }

  function updateSequentialSelection() {
    if (!sequentialPlayback) return
    const endPiece = playbackFile._endPiece
    if (playbackBoostFrom !== null) {
      if (selectionFrom !== null) torrent.deselect(selectionFrom, selectionTo)
      if (boostFrom !== null) torrent._deselect(boostFrom, boostTo, true)
      selectionFrom = null
      selectionTo = null
      boostFrom = null
      boostTo = null
      return
    }
    while (nextPiece <= endPiece && torrent.bitfield.get(nextPiece)) {
      nextPiece += 1
    }
    if (nextPiece > endPiece) {
      if (selectionFrom !== null) torrent.deselect(selectionFrom, selectionTo)
      if (boostFrom !== null) torrent._deselect(boostFrom, boostTo, true)
      selectionFrom = null
      selectionTo = null
      boostFrom = null
      boostTo = null
      return
    }
    const to = Math.min(nextPiece + sequentialWindowPieces() - 1, endPiece)
    if (selectionFrom !== nextPiece || selectionTo !== to) {
      if (selectionFrom !== null) torrent.deselect(selectionFrom, selectionTo)
      torrent.select(nextPiece, to, 0)
      selectionFrom = nextPiece
      selectionTo = to
    }

    const priorityTo = Math.min(nextPiece + 1, endPiece)
    if (playbackBoostFrom !== null) {
      if (boostFrom !== null) torrent._deselect(boostFrom, boostTo, true)
      boostFrom = null
      boostTo = null
    } else if (boostFrom !== nextPiece || boostTo !== priorityTo) {
      if (boostFrom !== null) torrent._deselect(boostFrom, boostTo, true)
      torrent._select(nextPiece, priorityTo, 10, null, true)
      torrent.critical(nextPiece, priorityTo)
      boostFrom = nextPiece
      boostTo = priorityTo
    }
  }
  updateSequentialSelection()

  const server = client.createServer()
  server.listen(0, '127.0.0.1', () => {
    const address = server.address()
    if (playbackFile && address && typeof address === 'object') {
      log({ type: 'stream', url: `http://127.0.0.1:${address.port}${playbackFile.streamURL}` })
    }
  })

  function selectedDownloaded() {
    return Math.min(selectedTotal, activeFiles.reduce((total, file) => total + file.downloaded, 0))
  }

  function emitProgress() {
    const downloaded = selectedDownloaded()
    const files = torrent.files.length <= 200
      ? torrent.files.map((file, index) => ({
        index,
        downloaded: file.downloaded || 0,
        total: file.length,
        selected: !hasSelection || selectedIndexes.has(index),
        path: file.path || file.name
      }))
      : undefined
    const pieceCount = torrent.pieces?.length || 0
    const bucketCount = Math.min(128, pieceCount)
    const pieceMap = pieceCount > 0
      ? Array.from({ length: bucketCount }, (_, bucket) => {
        const start = Math.floor(bucket * pieceCount / bucketCount)
        const end = Math.max(start + 1, Math.floor((bucket + 1) * pieceCount / bucketCount))
        let done = 0
        for (let piece = start; piece < end; piece += 1) {
          if (torrent.bitfield?.get(piece)) done += 1
        }
        return done / (end - start)
      })
      : undefined
    log({
      type: 'progress',
      downloaded,
      total: selectedTotal,
      speed: torrent.downloadSpeed,
      progress: selectedTotal > 0 ? downloaded / selectedTotal : 0,
      peers: torrent.numPeers,
      playbackDownloaded: playbackFile?.downloaded || 0,
      playbackTotal: playbackFile?.length || 0,
      files,
      pieceMap
    })
  }

  function completeIfSelectedFilesDone() {
    if (finished || !activeFiles.every(file => file.done)) return
    finished = true
    if (progressTimer) clearInterval(progressTimer)
    emitProgress()
    log({ type: 'done', path: finalPath })
    if (seedMinutes <= 0) {
      process.exit(0)
    }
    setTimeout(() => process.exit(0), seedMinutes * 60_000)
  }

  let progressTick = 0
  progressTimer = setInterval(() => {
    updateSequentialSelection()
    updatePlaybackBoost()
    cancelFarRequests()
    rescuePlaybackStuckPiece()
    rescueStuckPiece()
    progressTick = (progressTick + 1) % 4
    if (progressTick === 0) emitProgress()
    completeIfSelectedFilesDone()
  }, 250)
  progressTimer.unref?.()
  emitProgress()
})
