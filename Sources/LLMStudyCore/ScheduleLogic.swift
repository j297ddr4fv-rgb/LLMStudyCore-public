import Foundation

struct CourseMeeting: Hashable {
    let weekday: Int
    let start: String
    let end: String
    let weeks: String
    let location: String
}

struct CourseDefinition: Hashable {
    let courseID: Int
    let courseName: String
    let meetings: [CourseMeeting]
}

struct CourseInstance: Identifiable, Hashable {
    let id: String
    let courseID: Int
    let courseName: String
    let classDate: Date
    let weekday: Int
    let startAt: Date
    let endAt: Date
    let location: String
}

enum Spring2026Schedule {
    static let week1Monday = isoDate("2026-03-02")
    static let totalWeeks = 15
    static let beforeMinutes = 5
    static let afterMinutes = 5

    static let courses: [CourseDefinition] = [
        CourseDefinition(courseID: 1, courseName: "军事理论", meetings: [
            CourseMeeting(weekday: 1, start: "14:30", end: "16:10", weeks: "1-15", location: "学武楼（1号楼）C206")
        ]),
        CourseDefinition(courseID: 2, courseName: "形势与政策（4）", meetings: [
            CourseMeeting(weekday: 1, start: "16:40", end: "18:20", weeks: "1-7 odd", location: "学武楼（1号楼）A304")
        ]),
        CourseDefinition(courseID: 3, courseName: "“四史”专题研究", meetings: [
            CourseMeeting(weekday: 2, start: "08:00", end: "09:40", weeks: "2-14 even", location: "学武楼（1号楼）C103")
        ]),
        CourseDefinition(courseID: 4, courseName: "生物信息学导论", meetings: [
            CourseMeeting(weekday: 2, start: "10:10", end: "11:50", weeks: "1-15", location: "学武楼（1号楼）A404")
        ]),
        CourseDefinition(courseID: 5, courseName: "微生物学与免疫学实验A", meetings: [
            CourseMeeting(weekday: 2, start: "14:30", end: "18:20", weeks: "1-15", location: "5号楼 B311")
        ]),
        CourseDefinition(courseID: 6, courseName: "中国古代建筑艺术史", meetings: [
            CourseMeeting(weekday: 2, start: "19:10", end: "20:50", weeks: "1-15", location: "学武楼（1号楼）A206")
        ]),
        CourseDefinition(courseID: 7, courseName: "细胞与显微技术实验A", meetings: [
            CourseMeeting(weekday: 3, start: "08:55", end: "11:50", weeks: "1-15", location: "5号楼 B413")
        ]),
        CourseDefinition(courseID: 8, courseName: "帆船（基础班1）", meetings: [
            CourseMeeting(weekday: 3, start: "14:30", end: "18:20", weeks: "8-15", location: "")
        ]),
        CourseDefinition(courseID: 9, courseName: "生物化学（下）", meetings: [
            CourseMeeting(weekday: 4, start: "08:55", end: "10:55", weeks: "1-14", location: "黄朝阳楼 G栋213")
        ]),
        CourseDefinition(courseID: 10, courseName: "生物信息学编程", meetings: [
            CourseMeeting(weekday: 4, start: "16:40", end: "18:20", weeks: "1-14", location: "曾宪祥楼201")
        ]),
        CourseDefinition(courseID: 11, courseName: "细胞生物学A", meetings: [
            CourseMeeting(weekday: 4, start: "19:10", end: "21:34", weeks: "1-14", location: "黄朝阳楼 G栋213")
        ]),
        CourseDefinition(courseID: 12, courseName: "习近平新时代中国特色社会主义思想概论", meetings: [
            CourseMeeting(weekday: 5, start: "10:10", end: "11:50", weeks: "1-14", location: "学武楼（1号楼）C105")
        ]),
        CourseDefinition(courseID: 13, courseName: "生物统计学", meetings: [
            CourseMeeting(weekday: 5, start: "14:30", end: "16:10", weeks: "1-10", location: "学武楼（1号楼）C305"),
            CourseMeeting(weekday: 5, start: "14:30", end: "16:10", weeks: "11-13", location: "曾宪祥楼201"),
            CourseMeeting(weekday: 5, start: "14:30", end: "16:10", weeks: "14", location: "学武楼（1号楼）C305")
        ])
    ]

    static func expandedInstances(calendar: Calendar = Calendar(identifier: .gregorian)) -> [CourseInstance] {
        let zone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        var calendar = calendar
        calendar.timeZone = zone
        var instances: [CourseInstance] = []

        for course in courses {
            for meeting in course.meetings {
                for week in parseWeekExpression(meeting.weeks).sorted() where (1...totalWeeks).contains(week) {
                    guard let classDate = calendar.date(byAdding: .day, value: (week - 1) * 7 + (meeting.weekday - 1), to: week1Monday),
                          let startAt = merge(date: classDate, time: meeting.start, calendar: calendar),
                          let endAt = merge(date: classDate, time: meeting.end, calendar: calendar) else {
                        continue
                    }
                    instances.append(
                        CourseInstance(
                            id: "\(course.courseID)-\(isoDay(classDate))-\(meeting.start.replacingOccurrences(of: ":", with: ""))",
                            courseID: course.courseID,
                            courseName: course.courseName,
                            classDate: classDate,
                            weekday: meeting.weekday,
                            startAt: startAt,
                            endAt: endAt,
                            location: meeting.location
                        )
                    )
                }
            }
        }

        return instances.sorted { $0.startAt < $1.startAt }
    }

    static func currentAndNext(now: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> (current: CourseInstance?, next: CourseInstance?) {
        let instances = expandedInstances(calendar: calendar)
        let current = instances.first {
            $0.startAt.addingTimeInterval(TimeInterval(-beforeMinutes * 60)) <= now &&
            $0.endAt.addingTimeInterval(TimeInterval(afterMinutes * 60)) >= now
        }
        let next = instances.first { $0.startAt > now }
        return (current, next)
    }

    static func parseWeekExpression(_ raw: String) -> Set<Int> {
        var values: Set<Int> = []

        for part in raw.split(separator: ",") {
            var token = part.trimmingCharacters(in: .whitespacesAndNewlines)
            var parity: String?
            if token.hasSuffix(" odd") {
                token.removeLast(4)
                parity = "odd"
            } else if token.hasSuffix(" even") {
                token.removeLast(5)
                parity = "even"
            }

            let rangeValues: Set<Int>
            if let dash = token.firstIndex(of: "-") {
                let startText = token[..<dash]
                let endText = token[token.index(after: dash)...]
                let start = Int(startText) ?? 0
                let end = Int(endText) ?? 0
                rangeValues = Set(start...end)
            } else {
                rangeValues = [Int(token) ?? 0]
            }

            let filtered = rangeValues.filter { value in
                switch parity {
                case "odd":
                    return value.isMultiple(of: 2) == false
                case "even":
                    return value.isMultiple(of: 2)
                default:
                    return true
                }
            }
            values.formUnion(filtered)
        }
        return values
    }

    private static func merge(date: Date, time: String, calendar: Calendar) -> Date? {
        let parts = time.split(separator: ":")
        guard parts.count == 2,
              let hour = Int(parts[0]),
              let minute = Int(parts[1]) else {
            return nil
        }
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date)
    }

    private static func isoDate(_ raw: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        return formatter.date(from: raw) ?? .distantPast
    }

    private static func isoDay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

