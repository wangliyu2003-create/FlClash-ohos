import { closeConcordSession, openConcordSession, sendConcordFrame } from 'core'

interface RpcError {
  code: number
  message: string
}

interface RpcEnvelope {
  jsonrpc: string
  id?: number
  method?: string
  params?: Object
  result?: Object
  error?: RpcError
}

interface ProtocolRange {
  min: number
  max: number
}

interface ClientInfo {
  name: string
  version: string
}

interface HelloParams {
  protocol: ProtocolRange
  client: ClientInfo
}

export default class ConcordSession {
  private handle: number = 0
  private nextId: number = 1
  private ready?: Promise<Object | undefined>
  private pending: Map<number, (frame: string) => void> = new Map()
  onEvent?: (frame: string) => void

  private getSession(): number {
    if (this.handle !== 0) return this.handle
    this.handle = openConcordSession((frame: string) => {
      const message = JSON.parse(frame) as RpcEnvelope
      if (typeof message.id === 'number') {
        const reply = this.pending.get(message.id)
        this.pending.delete(message.id)
        reply?.(frame)
      } else {
        this.onEvent?.(frame)
      }
    })
    return this.handle
  }

  private failure(id: number, message: string): string {
    const frame: RpcEnvelope = { jsonrpc: '2.0', id, error: { code: -32000, message } }
    return JSON.stringify(frame)
  }

  forward(frame: string, reply: (value: string) => void): void {
    const request = JSON.parse(frame) as RpcEnvelope
    const id = request.id
    if (typeof id !== 'number') {
      sendConcordFrame(this.getSession(), frame)
      reply('null')
      return
    }
    const timer = setTimeout(() => {
      this.pending.delete(id)
      reply(this.failure(id, 'Concord request timed out'))
    }, 60000)
    this.pending.set(id, (value: string) => {
      clearTimeout(timer)
      reply(value)
    })
    if (!sendConcordFrame(this.getSession(), frame)) {
      const complete = this.pending.get(id)
      this.pending.delete(id)
      complete?.(this.failure(id, 'Concord session is unavailable'))
    }
  }

  private request(method: string, params?: Object): Promise<Object | undefined> {
    const message: RpcEnvelope = { jsonrpc: '2.0', id: this.nextId++, method, params }
    return new Promise<Object | undefined>((resolve, reject) => {
      this.forward(JSON.stringify(message), (frame: string) => {
        const response = JSON.parse(frame) as RpcEnvelope
        if (response.error) {
          reject(new Error(response.error.message))
        } else {
          resolve(response.result)
        }
      })
    })
  }

  async call(method: string, params?: Object): Promise<Object | undefined> {
    if (!this.ready) {
      const hello: HelloParams = {
        protocol: { min: 1, max: 1 },
        client: { name: 'FlClash-ohos', version: '0.8.99' },
      }
      this.ready = this.request('core.hello', hello).catch((error: Error) => {
        this.ready = undefined
        throw error
      })
    }
    await this.ready
    return this.request(method, params)
  }

  close(): void {
    closeConcordSession(this.handle)
    this.handle = 0
    this.ready = undefined
    this.pending.forEach((reply: (value: string) => void, id: number) => {
      reply(this.failure(id, 'Concord session closed'))
    })
    this.pending.clear()
    this.onEvent = undefined
  }
}
