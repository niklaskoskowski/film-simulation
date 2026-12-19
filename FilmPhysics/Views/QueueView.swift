import SwiftUI

struct QueueView: View {
    @Environment(FrameStore.self) private var store
    @Environment(DevelopmentQueue.self) private var queue
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 12) {
                ScreenHeader(title: "Development", subtitle: "Local darkroom")
                summary
                ScrollView {
                    VStack(spacing: 10) {
                        if queue.jobs.isEmpty {
                            empty
                        }
                        ForEach(queue.jobs) { job in
                            JobCard(job: job)
                        }
                        footer
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 30)
                }
            }
        }
    }

    private var summary: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 18) {
                    stat("To develop", "\(queue.toDevelopCount)")
                    stat("Waiting", "\(queue.waitingCount)")
                    stat("Est. queue", formatDuration(queue.estimatedQueueSeconds))
                }
                HStack(spacing: 8) {
                    Button {
                        queue.isQueuePaused.toggle()
                    } label: {
                        Label(queue.isQueuePaused ? "Resume all" : "Pause all",
                              systemImage: queue.isQueuePaused ? "play.fill" : "pause.fill")
                            .font(Theme.mono(11, weight: .bold))
                    }
                    .buttonStyle(.bordered)
                    if queue.lowStorage {
                        TechLabel("Low storage · paused", color: Theme.red)
                    }
                }
            }
            Spacer()
            VStack(spacing: 4) {
                ThermalGauge(level: queue.thermal, size: 58)
                TechLabel(queue.thermal.label, color: Theme.thermalColor(queue.thermal))
            }
        }
        .panel()
        .padding(.horizontal, 16)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            TechLabel(label)
            ValueText(text: value, size: 20)
        }
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.seal").font(.system(size: 30)).foregroundStyle(Theme.green)
            TechLabel("Nothing to develop")
            Text("Shoot or import a frame. It is developed here, on this iPhone.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.label)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .panel()
    }

    private var footer: some View {
        Text("Development runs only on this device — no uploads. If you leave the app, development pauses and continues when you return. At a critical thermal state it waits until the iPhone cools down.")
            .font(.system(size: 12))
            .foregroundStyle(Theme.label)
            .padding(.top, 8)
    }
}

struct JobCard: View {
    let job: DevelopmentQueue.Job
    @Environment(FrameStore.self) private var store
    @Environment(DevelopmentQueue.self) private var queue

    private var isActive: Bool { queue.activeVersionID == job.version.id }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                if let img = store.thumbnail(for: job.frame) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Theme.panel
                }
            }
            .frame(width: 72, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.stroke))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(job.version.stock.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    if job.version.fastDevelop { TechLabel("Fast", color: Theme.amber) }
                    Spacer()
                    StatusBadge(status: job.version.status)
                }
                ProgressView(value: isActive ? queue.progress : job.version.progress)
                    .tint(Theme.amber)
                HStack {
                    TechLabel(isActive ? queue.phase : (job.version.status == .paused ? "Paused" : "Waiting"))
                        .lineLimit(1)
                    Spacer()
                    let remaining = isActive ? (queue.activeRemaining ?? 0) : queue.estimate(for: job.version)
                    ValueText(text: "≈" + formatDuration(remaining), size: 11, color: Theme.label)
                }
                HStack(spacing: 8) {
                    if job.version.status == .paused {
                        smallButton("Resume", "play.fill") { queue.resume(job.version.id, frameID: job.frame.id) }
                    } else {
                        smallButton("Pause", "pause.fill") { queue.pause(job.version.id, frameID: job.frame.id) }
                    }
                    if !job.version.fastDevelop {
                        smallButton("Fast", "hare.fill") { queue.fastDevelop(job.version.id, frameID: job.frame.id) }
                    }
                    smallButton("Cancel", "xmark") { queue.cancel(job.version.id, frameID: job.frame.id) }
                }
            }
        }
        .panel(padding: 10)
    }

    private func smallButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(Theme.mono(10, weight: .bold))
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(Capsule().fill(Theme.background))
                .overlay(Capsule().strokeBorder(Theme.stroke))
        }
        .foregroundStyle(Theme.text)
        .buttonStyle(.plain)
    }
}
