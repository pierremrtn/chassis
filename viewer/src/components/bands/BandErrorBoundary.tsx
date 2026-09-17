import { Component, type ReactNode } from 'react'

/**
 * Keeps one view's failure from taking the whole viewer down: the band
 * shows the error and a way to try again, the other bands keep working.
 */
export class BandErrorBoundary extends Component<{ name: string; children: ReactNode }, { error: Error | null }> {
  state: { error: Error | null } = { error: null }

  static getDerivedStateFromError(error: Error): { error: Error } {
    return { error }
  }

  render(): ReactNode {
    if (this.state.error) {
      return (
        <section className="band bandError">
          <div className="empty">
            <h3>The {this.props.name} view hit an error</h3>
            <p className="mono">{this.state.error.message}</p>
            <button className="btn" onClick={() => this.setState({ error: null })}>
              Try again
            </button>
          </div>
        </section>
      )
    }
    return this.props.children
  }
}
