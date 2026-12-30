# One start of a new version on a copy of the store: it reads every chat, and one turn runs. After cage.py.
s=Server(NEW,'the next one, once'); a=s.read(); ok('every chat is read',all(isinstance(v,int) for v in a.values()),f'{len(a)} chats, {sum(v for v in a.values() if isinstance(v,int))} entries'); turn(s,'once'); s.off()
print('ALL GOOD' if not BAD else f'NOT GOOD: {BAD}')
