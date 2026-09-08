class const Todo({
  required final String id,
  required final String title,
  required final bool isCompleted,
}) {
  // Telemetry encodes objects through `toJson()`: with it, a todo shows its
  // fields in the viewer and in `dart run chassis_devtools:query`; without
  // it, only `Instance of 'Todo'`.
  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'isCompleted': isCompleted,
  };

  Todo copyWith({String? id, String? title, bool? isCompleted}) {
    return Todo(
      id: id ?? this.id,
      title: title ?? this.title,
      isCompleted: isCompleted ?? this.isCompleted,
    );
  }
}
