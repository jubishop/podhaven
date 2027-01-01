// Copyright Justin Bishop, 2027

public enum WaitError: Error {
  case noValue(String)
  case conditionUnmet(String)
}
