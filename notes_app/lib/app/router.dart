import 'package:go_router/go_router.dart';

import '../features/notes/presentation/home_screen.dart';
import '../features/notes/presentation/note_editor_screen.dart';

final router = GoRouter(
  initialLocation: '/',
  routes: [
    GoRoute(
      path: '/',
      name: 'home',
      builder: (context, state) => const HomeScreen(),
    ),
    GoRoute(
      path: '/note/:id',
      name: 'note',
      builder: (context, state) =>
          NoteEditorScreen(noteId: state.pathParameters['id']!),
    ),
  ],
);
