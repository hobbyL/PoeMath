// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'check_in.dart';

// **************************************************************************
// TypeAdapterGenerator
// **************************************************************************

class CheckInAdapter extends TypeAdapter<CheckIn> {
  @override
  final int typeId = 12;

  @override
  CheckIn read(BinaryReader reader) {
    final numOfFields = reader.readByte();
    final fields = <int, dynamic>{
      for (int i = 0; i < numOfFields; i++) reader.readByte(): reader.read(),
    };
    return CheckIn(
      profileId: fields[0] as String,
      date: fields[1] as String,
      poemCount: fields[2] as int,
      mathCorrectCount: fields[3] as int,
      starsEarned: fields[4] as int,
      durationSeconds: fields[5] as int,
      isCheckedIn: fields[6] == null ? true : fields[6] as bool,
      mathTotalCount: fields[7] == null ? 0 : fields[7] as int,
      activitySources: fields[8] == null ? 0 : fields[8] as int,
      appliedActivityIds: fields[9] == null
          ? []
          : (fields[9] as List).cast<String>(),
      isMakeUp: fields[10] == null ? false : fields[10] as bool,
      usedMakeUpCard: fields[11] == null ? false : fields[11] as bool,
      streakCardRewardGranted: fields[12] == null ? false : fields[12] as bool,
      isParentMakeUp: fields[13] == null ? false : fields[13] as bool,
    );
  }

  @override
  void write(BinaryWriter writer, CheckIn obj) {
    writer
      ..writeByte(14)
      ..writeByte(0)
      ..write(obj.profileId)
      ..writeByte(1)
      ..write(obj.date)
      ..writeByte(2)
      ..write(obj.poemCount)
      ..writeByte(3)
      ..write(obj.mathCorrectCount)
      ..writeByte(4)
      ..write(obj.starsEarned)
      ..writeByte(5)
      ..write(obj.durationSeconds)
      ..writeByte(6)
      ..write(obj.isCheckedIn)
      ..writeByte(7)
      ..write(obj.mathTotalCount)
      ..writeByte(8)
      ..write(obj.activitySources)
      ..writeByte(9)
      ..write(obj.appliedActivityIds)
      ..writeByte(10)
      ..write(obj.isMakeUp)
      ..writeByte(11)
      ..write(obj.usedMakeUpCard)
      ..writeByte(12)
      ..write(obj.streakCardRewardGranted)
      ..writeByte(13)
      ..write(obj.isParentMakeUp);
  }

  @override
  int get hashCode => typeId.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CheckInAdapter &&
          runtimeType == other.runtimeType &&
          typeId == other.typeId;
}
